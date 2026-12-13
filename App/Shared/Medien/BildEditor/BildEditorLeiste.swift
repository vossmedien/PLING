import MNCore
import SwiftUI

/// Colours of the editor's chrome. The iPhone stage stays dark like the viewer; the Mac follows the appearance.
enum BildEditorStil {
    #if os(macOS)
    static var buehne: Color { Theme.bgBase }
    static var leiste: Color { Theme.bgBase }
    static var symbol: Color { Theme.textPrimary }
    static var gedimmt: Color { Theme.textSecondary }
    static var linie: Color { Theme.line }
    #else
    static var buehne: Color { .black }
    static var leiste: Color { .black }
    static var symbol: Color { .white }
    static var gedimmt: Color { .white.opacity(0.6) }
    static var linie: Color { .white.opacity(0.16) }
    #endif
}

/// One symbol button with a German label, a selected state that is not colour alone, and a 44-pt target.
struct BildEditorKnopf: View {
    let symbol: String
    let name: String
    var kuerzel: String?
    var gewaehlt = false
    let kennung: String
    let aktion: () -> Void

    @Environment(\.isEnabled) private var aktiv

    var body: some View {
        Button(action: aktion) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(gewaehlt ? Theme.cyan : BildEditorStil.symbol)
                .opacity(aktiv ? 1 : 0.35)
                .frame(width: 36, height: 32)
                .background(RoundedRectangle(cornerRadius: 8).fill(gewaehlt ? Theme.cyan.opacity(0.18) : .clear))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(gewaehlt ? Theme.cyan : .clear, lineWidth: 1))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(kuerzel.map { "\(name) (\($0))" } ?? name)
        .accessibilityLabel(name)
        .accessibilityValue(gewaehlt ? "ausgewählt" : "")
        .accessibilityAddTraits(gewaehlt ? .isSelected : [])
        .accessibilityShowsLargeContentViewer { Label(name, systemImage: symbol) }
        .accessibilityIdentifier(kennung)
    }
}

/// The eight colours. The chosen one carries a ring and a check mark, and every colour has a spoken name.
struct BildEditorFarbreihe: View {
    @Binding var farbe: EditorFarbe
    var nachWahl: () -> Void = {}

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(EditorFarbe.palette.enumerated()), id: \.element) { index, eintrag in
                let gewaehlt = eintrag == farbe
                Button {
                    farbe = eintrag
                    nachWahl()
                } label: {
                    ZStack {
                        Circle().fill(eintrag.farbe).frame(width: 22, height: 22)
                            .overlay(Circle().stroke(BildEditorStil.gedimmt, lineWidth: 0.5))
                        if gewaehlt {
                            Circle().stroke(BildEditorStil.symbol, lineWidth: 2).frame(width: 29, height: 29)
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy))
                                .foregroundStyle(eintrag.kontrast.farbe)
                        }
                    }
                    .frame(minWidth: 36, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(eintrag.name) (\(index + 1))")
                .accessibilityLabel("Farbe \(eintrag.name)")
                .accessibilityValue(gewaehlt ? "ausgewählt" : "")
                .accessibilityAddTraits(gewaehlt ? .isSelected : [])
                .accessibilityIdentifier("bildeditor.farbe.\(index + 1)")
            }
        }
    }
}

/// Three stroke widths as dots of growing size.
struct BildEditorStaerken: View {
    @Binding var staerke: StrichStaerke

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(StrichStaerke.allCases.enumerated()), id: \.element) { index, eintrag in
                let gewaehlt = eintrag == staerke
                Button { staerke = eintrag } label: {
                    Circle().fill(BildEditorStil.symbol)
                        .frame(width: CGFloat(6 + index * 5), height: CGFloat(6 + index * 5))
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 8).fill(gewaehlt ? Theme.cyan.opacity(0.18) : .clear))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(gewaehlt ? Theme.cyan : .clear, lineWidth: 1))
                        .frame(minWidth: 36, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Stärke \(eintrag.name)")
                .accessibilityLabel("Stärke \(eintrag.name)")
                .accessibilityValue(gewaehlt ? "ausgewählt" : "")
                .accessibilityAddTraits(gewaehlt ? .isSelected : [])
                .accessibilityIdentifier("bildeditor.staerke.\(eintrag.name)")
            }
        }
    }
}

/// Text with or without a filled label.
struct BildEditorTextStil: View {
    @Binding var stil: TextStil
    var nachWahl: () -> Void = {}

    var body: some View {
        HStack(spacing: 2) {
            knopf(.ohneFlaeche, symbol: "textformat", name: "Text ohne Fläche")
            knopf(.mitFlaeche, symbol: "a.square.fill", name: "Text mit Fläche")
        }
    }

    private func knopf(_ wert: TextStil, symbol: String, name: String) -> some View {
        BildEditorKnopf(symbol: symbol, name: name, gewaehlt: stil == wert,
                        kennung: "bildeditor.textstil.\(wert == .mitFlaeche ? "flaeche" : "ohne")") {
            stil = wert
            nachWahl()
        }
    }
}

/// The crop mode's own bar: ratios, turn, reset.
struct BildEditorZuschnittLeiste: View {
    @Bindable var modell: BildEditorModell

    var body: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(BildSeitenverhaeltnis.allCases) { eintrag in
                        let gewaehlt = modell.seitenverhaeltnis == eintrag
                        Button { modell.setze(eintrag) } label: {
                            Text(eintrag.rawValue)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(gewaehlt ? Theme.cyan : BildEditorStil.symbol)
                                .padding(.horizontal, 10).frame(minHeight: 30)
                                .background(Capsule().fill(gewaehlt ? Theme.cyan.opacity(0.18) : .clear))
                                .overlay(Capsule().stroke(gewaehlt ? Theme.cyan : BildEditorStil.linie, lineWidth: 1))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Seitenverhältnis \(eintrag.rawValue)")
                        .accessibilityValue(gewaehlt ? "ausgewählt" : "")
                        .accessibilityAddTraits(gewaehlt ? .isSelected : [])
                        .accessibilityIdentifier("bildeditor.verhaeltnis.\(eintrag.rawValue)")
                    }
                }
            }
            BildEditorKnopf(symbol: "rotate.left", name: "Links drehen 90°", kuerzel: "R",
                            kennung: "bildeditor.drehen") { modell.zuschnittDrehen() }
            BildEditorKnopf(symbol: "arrow.counterclockwise", name: "Zurücksetzen",
                            kennung: "bildeditor.zuschnitt.zuruecksetzen") { modell.zuschnittZuruecksetzen() }
        }
    }
}
