import SwiftUI

/// Text scramble: display only. The source string is never touched.
nonisolated enum GlitchScramble {
    static let rauschzeichen = Array("▓▒░#%&/=+<>?")

    /// All frames of one run; the last one is exactly `text`.
    static func bilder(_ text: String, zufall: () -> Double) -> [String] {
        let zeichen = Array(text)
        let rauschen = zeichen.map { $0.isWhitespace ? $0 : rauschzeichen[Int(zufall() * Double(rauschzeichen.count))] }
        var bilder: [String] = []
        for schritt in 0 ..< GlitchVorgaben.scrambleSchritte {
            let schnitt = Int((Double(zeichen.count) * Double(schritt) / Double(GlitchVorgaben.scrambleSchritte)).rounded(.up))
            bilder.append(String(zeichen[..<schnitt] + rauschen[schnitt...]))
        }
        bilder.append(text)
        return bilder
    }

    static func ablauf(_ text: String, zufall: () -> Double) -> GlitchAblauf<String?> {
        let schritte = bilder(text, zufall: zufall).dropLast().map { Optional($0) }
        return GlitchAblauf(dauer: GlitchVorgaben.scrambleTakt * Double(schritte.count), bilder: Array(schritte), ruhe: nil)
    }

    /// The same run with a font channel: every noise character also takes one of the jump fonts, the letters not yet
    /// reached keep the rest writing. So a scramble reads as a writing change, not only as noise.
    static func schriftAblauf(_ text: String, zufall: () -> Double) -> GlitchAblauf<GlitchSchriftBild?> {
        let ursprung = Array(text)
        var rahmen: [GlitchSchriftBild?] = []
        for anzeige in bilder(text, zufall: zufall).dropLast() {
            let zeichen = Array(anzeige)
            let schriften = ursprung.indices.map { index in
                guard index < zeichen.count, index < ursprung.count, zeichen[index] != ursprung[index] else { return GlitchSchrift.mono }
                return GlitchSchrift.springend[Int(zufall() * Double(GlitchSchrift.springend.count)) % GlitchSchrift.springend.count]
            }
            rahmen.append(GlitchSchriftBild(anzeige: anzeige, schriften: schriften))
        }
        return GlitchAblauf(dauer: GlitchVorgaben.scrambleTakt * Double(rahmen.count), bilder: rahmen, ruhe: nil)
    }
}

/// A chat name with hover scramble. The real text keeps the layout; only an overlay changes for 330 ms.
struct GlitchText: View {
    let text: String
    @State private var anzeige: String?
    @State private var lauf: Int?
    @GlitchFensterAktiv private var fensterAktiv

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .opacity(anzeige == nil ? 1 : 0)
            .overlay(alignment: .leading) {
                if let anzeige { Text(anzeige).lineLimit(1).truncationMode(.tail).accessibilityHidden(true) }
            }
            .accessibilityLabel(text)
            .onHover { drin in if drin { starten() } }
            .onChange(of: text) { _, _ in stoppen() }
            .onDisappear { stoppen() }
    }

    private func starten() {
        let system = GlitchSystem.shared
        guard lauf == nil, system.ausloesen(.hover, fensterLebendig: fensterAktiv) else { return }
        lauf = system.abspielen(GlitchScramble.ablauf(text) { Double.random(in: 0 ..< 1) }) { bild in
            anzeige = bild
            if bild == nil { lauf = nil }
        }
    }

    private func stoppen() {
        if let lauf { GlitchSystem.shared.stoppen(lauf) }
    }
}
