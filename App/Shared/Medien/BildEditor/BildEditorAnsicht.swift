import MNCore
import SwiftUI

/// Loads the picture off the main thread and shows the editor, or says why it cannot.
struct BildEditorBlatt: View {
    let url: URL
    var originalname: String?
    var start = BildBearbeitung()
    var kopieHinweis = false
    let onFertig: (BildEditorErgebnis) -> Void
    let onAbbrechen: () -> Void

    @State private var modell: BildEditorModell?
    @State private var fehler = false

    var body: some View {
        Group {
            if let modell {
                BildEditorAnsicht(modell: modell, kopieHinweis: kopieHinweis, onFertig: onFertig, onAbbrechen: onAbbrechen)
            } else if fehler {
                VStack(spacing: 14) {
                    Image(systemName: "photo.badge.exclamationmark").font(.system(size: 34))
                        .foregroundStyle(BildEditorStil.gedimmt)
                    Text("Dieses Bild lässt sich nicht bearbeiten.")
                        .font(.headline).foregroundStyle(BildEditorStil.symbol)
                        .multilineTextAlignment(.center)
                    Button("Schließen", action: onAbbrechen)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("bildeditor.fehler.schliessen")
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(BildEditorStil.buehne)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(BildEditorStil.buehne)
            }
        }
        .task {
            guard modell == nil, !fehler else { return }
            let url = url
            let bild = await Task.detached(priority: .userInitiated) { BildExport.laden(url) }.value
            if let bild {
                modell = BildEditorModell(quelle: bild, originalname: originalname ?? url.lastPathComponent, start: start)
            } else {
                fehler = true
            }
        }
        #if os(macOS)
        .frame(minWidth: 720, idealWidth: 900, minHeight: 560, idealHeight: 680)
        #endif
    }
}

/// The editor: bars, canvas, typing, crop mode, the stepped Escape and the export.
struct BildEditorAnsicht: View {
    @Bindable var modell: BildEditorModell
    var kopieHinweis = false
    let onFertig: (BildEditorErgebnis) -> Void
    let onAbbrechen: () -> Void

    @State private var fragtVerwerfen = false
    @State private var zeigtEmoji = false
    @FocusState private var textFokus: Bool
    @FocusState private var tastenFokus: Bool

    var body: some View {
        VStack(spacing: 0) {
            kopf
            if kopieHinweis, !modell.imZuschnitt {
                Text("Kopie · das Original bleibt unverändert")
                    .font(.caption).foregroundStyle(BildEditorStil.gedimmt)
                    .padding(.bottom, 4)
                    .accessibilityIdentifier("bildeditor.kopie.hinweis")
            }
            #if os(macOS)
            optionen
            Divider().overlay(BildEditorStil.linie)
            #endif
            ZStack {
                BildEditorLeinwand(modell: modell)
                    // The export writes the state „Fertig“ saw; nothing is drawn into it meanwhile.
                    .allowsHitTesting(!modell.exportiert)
                if modell.tipptText { texteingabe }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #if os(macOS)
            statuszeile
            #else
            optionen
            fuss
            #endif
        }
        .background(BildEditorStil.buehne)
        .background { tastenkuerzel }
        .focusable()
        .focused($tastenFokus)
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { taste($0) }
        .onAppear { tastenFokus = true }
        .onChange(of: modell.tipptText) { _, tippt in
            textFokus = tippt
            if !tippt { tastenFokus = true }
        }
        .confirmationDialog("Änderungen verwerfen?", isPresented: $fragtVerwerfen, titleVisibility: .visible) {
            Button("Verwerfen", role: .destructive, action: onAbbrechen)
            Button("Weiter bearbeiten", role: .cancel) {}
        } message: {
            Text("Deine Zeichnungen und Texte gehen verloren.")
        }
        .alert("Speichern fehlgeschlagen", isPresented: $modell.exportFehler) {
            Button("Erneut versuchen") { fertig() }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Das bearbeitete Bild konnte nicht geschrieben werden. Deine Änderungen sind noch da.")
        }
        #if os(iOS)
        .sheet(isPresented: $zeigtEmoji) {
            emojiAuswahl.presentationDetents([.medium, .large])
        }
        .statusBarHidden()
        #endif
        .accessibilityIdentifier("bildeditor")
    }

    // MARK: Bars

    private var kopf: some View {
        HStack(spacing: 2) {
            if modell.imZuschnitt {
                Button("Abbrechen") { modell.zuschnittAbbrechen() }
                    .buttonStyle(.plain).foregroundStyle(BildEditorStil.symbol)
                    .frame(minHeight: 44).padding(.horizontal, 8)
                    .accessibilityIdentifier("bildeditor.zuschnitt.abbrechen")
            } else {
                BildEditorKnopf(symbol: "xmark", name: "Abbrechen", kuerzel: "Esc", kennung: "bildeditor.abbrechen") {
                    if modell.tipptText { modell.textFertig() } else { abbrechen() }
                }
                BildEditorKnopf(symbol: "arrow.uturn.backward", name: "Rückgängig", kuerzel: "⌘Z",
                                kennung: "bildeditor.rueckgaengig") { modell.rueckgaengig() }
                    .disabled(!modell.kannRueckgaengig)
                BildEditorKnopf(symbol: "arrow.uturn.forward", name: "Wiederholen", kuerzel: "⇧⌘Z",
                                kennung: "bildeditor.wiederholen") { modell.wiederholen() }
                    .disabled(!modell.kannWiederholen)
            }
            Spacer(minLength: 8)
            #if os(macOS)
            if modell.imZuschnitt { BildEditorZuschnittLeiste(modell: modell) } else { werkzeuge }
            Spacer(minLength: 8)
            #endif
            Button(action: bestaetigen) {
                ZStack {
                    Text(modell.imZuschnitt ? "Übernehmen" : "Fertig").opacity(modell.exportiert ? 0 : 1)
                    if modell.exportiert { ProgressView().controlSize(.small) }
                }
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, 14).frame(minHeight: 32)
                .background(Capsule().fill(Theme.cyan))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(modell.exportiert)
            .help(modell.imZuschnitt ? "Übernehmen (↩)" : "Fertig (⌘↩)")
            .accessibilityIdentifier(modell.imZuschnitt ? "bildeditor.zuschnitt.uebernehmen" : "bildeditor.fertig")
        }
        .padding(.horizontal, 8)
        .background(BildEditorStil.leiste)
    }

    private var werkzeuge: some View {
        HStack(spacing: 2) {
            BildEditorKnopf(symbol: "crop.rotate", name: "Zuschneiden und Drehen", kuerzel: "C",
                            kennung: "bildeditor.zuschneiden") { modell.zuschnittBeginn() }
            BildEditorKnopf(symbol: "face.smiling", name: "Emoji", kuerzel: "E", kennung: "bildeditor.emoji") {
                zeigtEmoji = true
            }
            #if os(macOS)
            .popover(isPresented: $zeigtEmoji, arrowEdge: .bottom) { emojiAuswahl }
            #endif
            BildEditorKnopf(symbol: "textformat", name: "Text", kuerzel: "T", gewaehlt: modell.tipptText,
                            kennung: "bildeditor.text") { modell.neuerText() }
            BildEditorKnopf(symbol: "scribble", name: "Stift", kuerzel: "P", gewaehlt: modell.stiftAktiv,
                            kennung: "bildeditor.stift") { stiftUmschalten() }
        }
        .disabled(modell.tipptText || modell.exportiert)
    }

    private var emojiAuswahl: some View {
        EmojiAuswahl(titel: "Emoji", breite: 320, hoehe: 390, kennung: "bildeditor.emojiauswahl") { symbol in
            modell.emoji(symbol)
            zeigtEmoji = false
        } onSchliessen: {
            zeigtEmoji = false
        }
    }

    private var textGewaehlt: Bool {
        if case .text = modell.gewaehlt { return true }
        return false
    }

    /// Colours and widths for the pen, colours and style for a text.
    @ViewBuilder private var optionen: some View {
        if !modell.imZuschnitt, modell.stiftAktiv || modell.tipptText || textGewaehlt {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    BildEditorFarbreihe(farbe: $modell.farbe) { modell.stilUebernehmen() }
                    Divider().frame(height: 22).overlay(BildEditorStil.linie)
                    if modell.stiftAktiv {
                        BildEditorStaerken(staerke: $modell.staerke)
                    } else {
                        BildEditorTextStil(stil: $modell.textStil) { modell.stilUebernehmen() }
                    }
                }
                .padding(.horizontal, 8)
            }
            .frame(maxWidth: .infinity)
            .background(BildEditorStil.leiste)
        }
    }

    #if os(iOS)
    @ViewBuilder private var fuss: some View {
        Group {
            if modell.imZuschnitt {
                BildEditorZuschnittLeiste(modell: modell).padding(.horizontal, 8)
            } else {
                HStack {
                    Spacer()
                    werkzeuge
                    Spacer()
                }
            }
        }
        .padding(.vertical, 2)
        .background(BildEditorStil.leiste)
    }
    #else
    private var statuszeile: some View {
        Text(modell.imZuschnitt
            ? "R dreht · ↩ übernimmt · Esc bricht ab"
            : "P Stift · T Text · E Emoji · C Zuschneiden · 1–8 Farbe · ⌘Z Rückgängig · ⌘↩ Fertig")
            .font(.caption).foregroundStyle(BildEditorStil.gedimmt)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(BildEditorStil.leiste)
            .accessibilityHidden(true)
    }
    #endif

    private var texteingabe: some View {
        ZStack {
            Color.black.opacity(0.55)
                .contentShape(Rectangle())
                .onTapGesture { modell.textFertig() }
                .accessibilityHidden(true)
            TextField("", text: $modell.eingabe, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 28, weight: .bold))
                .multilineTextAlignment(.center)
                .foregroundStyle(modell.textStil == .mitFlaeche ? modell.farbe.kontrast.farbe : modell.farbe.farbe)
                .tint(Theme.cyan)
                // Own placeholder: the system prompt is neither centred on the Mac nor readable on the dimmed picture.
                .overlay {
                    if modell.eingabe.isEmpty {
                        Text("Text").font(.system(size: 28, weight: .bold)).foregroundStyle(.white.opacity(0.6))
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 9)
                    .fill(modell.textStil == .mitFlaeche ? modell.farbe.farbe : .clear))
                .padding(.horizontal, 24)
                .frame(maxWidth: 520)
                .focused($textFokus)
                #if os(macOS)
                .onSubmit { modell.textFertig() }
                #endif
                .accessibilityLabel("Text eingeben")
                .accessibilityIdentifier("bildeditor.texteingabe")
        }
        .onAppear { textFokus = true }
    }

    // MARK: Actions

    private func stiftUmschalten() {
        modell.stiftAktiv.toggle()
        if modell.stiftAktiv { modell.auswahl = nil }
    }

    private func abbrechen() {
        // A running export still delivers its result; leaving now would hand on a discarded edit.
        guard !modell.exportiert else { return }
        if modell.hatAenderungen { fragtVerwerfen = true } else { onAbbrechen() }
    }

    private func bestaetigen() {
        if modell.tipptText {
            modell.textFertig()
        } else if modell.imZuschnitt {
            modell.zuschnittUebernehmen()
        } else {
            fertig()
        }
    }

    private func fertig() {
        Task {
            if let ergebnis = await modell.fertig() { onFertig(ergebnis) }
        }
    }

    /// Escape steps back one level at a time: typing, selection, crop, then the editor itself.
    private func escape() {
        if modell.tipptText {
            modell.textFertig()
        } else if modell.imZuschnitt {
            modell.zuschnittAbbrechen()
        } else if modell.auswahl != nil {
            modell.auswahl = nil
        } else {
            abbrechen()
        }
    }

    // MARK: Keyboard

    /// Command shortcuts as hidden buttons, so they also work while a text field has the focus.
    private var tastenkuerzel: some View {
        Group {
            Button("") { modell.rueckgaengig() }.keyboardShortcut("z", modifiers: .command)
            Button("") { modell.wiederholen() }.keyboardShortcut("z", modifiers: [.command, .shift])
            Button("") { bestaetigen() }.keyboardShortcut(.return, modifiers: .command)
            Button("") { escape() }.keyboardShortcut(.cancelAction)
            Button("") { modell.setzeZoom(modell.zoom * 1.5) }.keyboardShortcut("+", modifiers: .command)
            Button("") { modell.setzeZoom(modell.zoom / 1.5) }.keyboardShortcut("-", modifiers: .command)
            Button("") { modell.setzeZoom(1) }.keyboardShortcut("0", modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    /// Single keys, only while nothing is being typed.
    private func taste(_ druck: KeyPress) -> KeyPress.Result {
        guard !modell.tipptText, !modell.exportiert,
              druck.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        if modell.imZuschnitt {
            switch druck.key {
            case .return: modell.zuschnittUebernehmen()
            case "r": modell.zuschnittDrehen()
            default: return .ignored
            }
            return .handled
        }
        let schritt = druck.modifiers.contains(.shift) ? 0.02 : 0.004
        switch druck.key {
        case "p": stiftUmschalten()
        case "t": modell.neuerText()
        case "e": zeigtEmoji = true
        case "c": modell.zuschnittBeginn()
        case "[": staerke(-1)
        case "]": staerke(1)
        case .delete, .deleteForward:
            guard let id = modell.auswahl else { return .ignored }
            modell.loesche(id)
        case .leftArrow, .rightArrow, .upArrow, .downArrow:
            guard let id = modell.auswahl else { return .ignored }
            modell.schiebe(id, x: druck.key == .leftArrow ? -schritt : druck.key == .rightArrow ? schritt : 0,
                           y: druck.key == .upArrow ? -schritt : druck.key == .downArrow ? schritt : 0)
        default:
            guard let ziffer = Int(druck.characters), (1...EditorFarbe.palette.count).contains(ziffer) else {
                return .ignored
            }
            modell.farbe = EditorFarbe.palette[ziffer - 1]
            modell.stilUebernehmen()
        }
        return .handled
    }

    private func staerke(_ richtung: Int) {
        let alle = StrichStaerke.allCases
        guard let index = alle.firstIndex(of: modell.staerke) else { return }
        modell.staerke = alle[min(max(index + richtung, 0), alle.count - 1)]
    }
}
