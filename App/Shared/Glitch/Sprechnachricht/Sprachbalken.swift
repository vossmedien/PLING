import Foundation

/// Bars of a voice note's waveform, independent of where they came from: the event (MSC1767/MSC3245)
/// or the decrypted file computed on this device. Both go through the same normalization, so a note
/// looks the same whichever source filled it.
nonisolated enum Sprachbalken {
    static let anzahl = 40
    /// Amplitudes in the event are integers from 0 to 1024; the file pass produces the same range.
    static let vollwert: UInt16 = 1024

    /// Normalizes and resamples to `anzahl` bars in 0…1. Peak normalization keeps quiet notes visible;
    /// the square root lifts the quiet parts without inventing peaks.
    static func reihe(aus roh: [UInt16], anzahl: Int = anzahl) -> [Double] {
        guard anzahl > 0, !roh.isEmpty else { return ersatz(anzahl: anzahl) }
        let gruppen = min(anzahl, roh.count)
        var werte: [Double] = []
        werte.reserveCapacity(gruppen)
        for index in 0 ..< gruppen {
            let start = index * roh.count / gruppen
            let ende = max(start + 1, (index + 1) * roh.count / gruppen)
            let summe = roh[start ..< min(ende, roh.count)].reduce(0.0) { $0 + Double($1) }
            werte.append(summe / Double(max(1, min(ende, roh.count) - start)))
        }
        let spitze = max(werte.max() ?? 0, 1)
        let balken = werte.map { min(1, max(0.06, sqrt($0 / spitze))) }
        guard gruppen < anzahl else { return balken }
        // Fewer samples than bars: repeat evenly instead of leaving half the control empty.
        return (0 ..< anzahl).map { balken[$0 * gruppen / anzahl] }
    }

    /// Fraction of the bar area under the pointer, clamped to the note. Tap and drag share it.
    static func anteil(x: Double, breite: Double) -> Double {
        guard breite > 0 else { return 0 }
        return min(1, max(0, x / breite))
    }

    /// Neutral bars while nothing is known yet; the control keeps its size and stays tappable.
    static func ersatz(anzahl: Int = anzahl) -> [Double] {
        (0 ..< max(1, anzahl)).map { index in 0.12 + 0.08 * Double(index % 4) }
    }
}

/// Time labels for the player: total before playing, position while playing.
nonisolated enum Sprachzeit {
    static let unbekannt = "–:––"

    /// Nil or non-finite becomes a dash placeholder; negative values count as zero.
    static func text(_ sekunden: TimeInterval?) -> String {
        guard let sekunden, sekunden.isFinite else { return unbekannt }
        let ganz = max(0, Int(sekunden.rounded(.down)))
        let stunden = ganz / 3600
        let minuten = (ganz % 3600) / 60
        let rest = ganz % 60
        if stunden > 0 {
            return String(format: "%d:%02d:%02d", stunden, minuten, rest)
        }
        return String(format: "%d:%02d", minuten, rest)
    }

    /// Spoken form for VoiceOver.
    static func gesprochen(_ sekunden: TimeInterval) -> String {
        let ganz = max(0, Int(sekunden.rounded()))
        let minuten = ganz / 60
        let rest = ganz % 60
        if minuten > 0 { return "\(minuten) Minuten \(rest) Sekunden" }
        return "\(rest) Sekunden"
    }
}

/// The playback rates. The order is the order of the menu and of VoiceOver's adjustable value.
nonisolated enum Sprachtempo {
    static let stufen: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.25, 2.5]
    static let standard: Double = 1
    static let schluessel = "messingno.sprechtempo"

    static func gueltig(_ tempo: Double) -> Double {
        stufen.min { abs($0 - tempo) < abs($1 - tempo) } ?? standard
    }

    static func text(_ tempo: Double) -> String {
        let wert = gueltig(tempo)
        let ganz = Int(wert)
        let rest = wert - Double(ganz)
        if rest == 0 { return "\(ganz)×" }
        if rest == 0.5 { return "\(ganz),5×" }
        if rest == 0.25 { return "\(ganz),25×" }
        if rest == 0.75 { return "\(ganz),75×" }
        return "\(wert)×"
    }

    /// VoiceOver's increment/decrement, wrapping at the ends.
    static func verschoben(_ tempo: Double, um schritte: Int) -> Double {
        guard let index = stufen.firstIndex(of: gueltig(tempo)) else { return standard }
        let ziel = (index + schritte) % stufen.count
        return stufen[(ziel + stufen.count) % stufen.count]
    }

    static func gespeichert() -> Double {
        let wert = UserDefaults.standard.double(forKey: schluessel)
        return wert == 0 ? standard : gueltig(wert)
    }

    static func speichern(_ tempo: Double) {
        UserDefaults.standard.set(gueltig(tempo), forKey: schluessel)
    }
}
