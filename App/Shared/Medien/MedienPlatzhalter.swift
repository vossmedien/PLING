import SwiftUI

/// The one placeholder for media that is still loading or cannot be shown. Pictures, GIFs, films and album tiles use
/// it instead of their own grey label, so every surface has the same box, the same corners and the same wording —
/// loading, error and the retry action differ only in content, never in size.
///
/// The glyph is a Pling pixel picture on the whole-pixel raster of `PlingMark`: a frame, a sun, a staircase mountain
/// and two glitch stripes in the brand colours. Nothing moves, so "Bewegung reduzieren" needs no extra path and
/// there is no flicker.
struct MedienPlatzhalter: View {
    enum Art: Equatable {
        case bild, gif, video, datei, sprache, sticker
    }

    enum Lage: Equatable {
        case laedt
        case fehler
    }

    var art: Art = .bild
    var lage: Lage = .fehler
    /// The exact box of the media; nil fills the space the caller gives.
    var groesse: CGSize?
    /// Only an error that can be tried again offers the button.
    var aufErneutLaden: (() -> Void)?
    /// Album tiles are too small for text and a button.
    var kompakt = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: groesse == nil ? 10 : 10)
                .fill(Theme.bgElevated)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line.opacity(0.6)))
            if kompakt {
                glyph(groesse: 34)
            } else {
                VStack(spacing: 8) {
                    glyph(groesse: 40)
                    Text(titel)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    if lage == .fehler, let aufErneutLaden {
                        Button("Erneut laden", action: aufErneutLaden)
                            .buttonStyle(.plain)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.cyan)
                            .accessibilityHint("Lädt das Medium noch einmal.")
                            .accessibilityIdentifier("medien.erneutLaden")
                    }
                    if lage == .laedt {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(12)
            }
        }
        .frame(width: groesse?.width, height: groesse?.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(barriereText)
        .accessibilityIdentifier("medien.platzhalter")
    }

    private var titel: String {
        switch (art, lage) {
        case (.bild, .laedt): "Bild wird geladen …"
        case (.bild, .fehler): "Bild nicht verfügbar"
        case (.sticker, .fehler): "Sticker nicht verfügbar"
        case (.gif, .laedt): "GIF wird geladen …"
        case (.gif, .fehler): "GIF nicht verfügbar"
        case (.video, .laedt): "Video wird geladen …"
        case (.video, .fehler): "Video nicht verfügbar"
        case (.datei, .fehler): "Datei nicht verfügbar"
        case (.sprache, .fehler): "Sprachnachricht nicht verfügbar"
        default: "Wird geladen …"
        }
    }

    /// Names the state and, on an error, the action — the button adds its own hint.
    private var barriereText: String {
        guard lage == .fehler else { return titel }
        return aufErneutLaden == nil ? titel : "\(titel). Erneut laden möglich."
    }

    private func glyph(groesse: CGFloat) -> some View {
        PixelMedienBild(breite: groesse, gerissen: lage == .fehler)
            .opacity(lage == .laedt ? 0.45 : 1)
            .accessibilityHidden(true)
    }
}

/// The pixel picture: a frame, a sun, a staircase mountain and — on an error — two glitch stripes in
/// cyan and magenta. Every cell is painted on a whole-pixel raster, like the Pling mark.
struct PixelMedienBild: View {
    var breite: CGFloat = 40
    /// A broken picture gets the glitch stripes; the loading state stays quiet.
    var gerissen = true

    /// 10 × 8 cells.
    private static let spalten = 10
    private static let zeilen = 8

    private static let rahmen: [(Int, Int)] = {
        var zellen: [(Int, Int)] = []
        for x in 1...8 { zellen.append((x, 0)); zellen.append((x, 7)) }
        for y in 1...6 { zellen.append((0, y)); zellen.append((9, y)) }
        return zellen
    }()
    private static let sonne: [(Int, Int)] = [(2, 2)]
    private static let berg: [(Int, Int)] = [(1, 5), (2, 5), (3, 4), (4, 3), (5, 4), (6, 5), (7, 5)]
    private static let rissCyan: [(Int, Int)] = [(4, 2), (5, 2), (6, 2), (7, 2)]
    private static let rissMagenta: [(Int, Int)] = [(2, 5), (3, 5), (4, 5)]

    private func zelle() -> CGFloat { max(1, breite / CGFloat(Self.spalten)).rounded() }

    var body: some View {
        let kante = zelle()
        let hoehe = kante * CGFloat(Self.zeilen)
        ZStack(alignment: .topLeading) {
            ForEach(Array(Self.rahmen.enumerated()), id: \.offset) { _, z in
                farbe(Theme.textSecondary.opacity(0.85), kante, z)
            }
            ForEach(Array(Self.sonne.enumerated()), id: \.offset) { _, z in
                farbe(Theme.textSecondary.opacity(0.85), kante, z)
            }
            ForEach(Array(Self.berg.enumerated()), id: \.offset) { _, z in
                farbe(Theme.textSecondary.opacity(0.7), kante, z)
            }
            if gerissen {
                // Two stripes offset by half a cell read as a glitch without moving.
                ForEach(Array(Self.rissCyan.enumerated()), id: \.offset) { _, z in
                    farbe(Theme.cyan.opacity(0.85), kante, z, versatz: kante * 0.35)
                }
                ForEach(Array(Self.rissMagenta.enumerated()), id: \.offset) { _, z in
                    farbe(Theme.magenta.opacity(0.85), kante, z, versatz: -kante * 0.35)
                }
            }
        }
        .frame(width: kante * CGFloat(Self.spalten), height: hoehe, alignment: .topLeading)
    }

    private func farbe(_ color: Color, _ kante: CGFloat, _ z: (Int, Int), versatz: CGFloat = 0) -> some View {
        Rectangle()
            .fill(color)
            .frame(width: kante, height: kante)
            .offset(x: CGFloat(z.0) * kante + versatz, y: CGFloat(z.1) * kante)
    }
}
