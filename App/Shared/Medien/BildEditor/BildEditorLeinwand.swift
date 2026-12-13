import MNCore
import SwiftUI

/// The picture with its layers. The base is an image view, the layers are drawn by the same kit function as the
/// export, so screen and file cannot drift apart. One finger draws or moves, two fingers zoom or shape a layer.
struct BildEditorLeinwand: View {
    @Bindable var modell: BildEditorModell

    private enum Zug { case keiner, strich, ebene, schwenk }

    @State private var art = Zug.keiner
    @State private var warGewaehlt = false
    @State private var schwenkStart = CGSize.zero
    @State private var zoomStart: CGFloat = 1
    @State private var kneift = false
    @State private var formt = false
    /// true while two fingers are down; falls back by itself when the system cancels the pinch without an end.
    @GestureState private var kneifAktiv = false
    /// Where the running drag began, and the drag a pinch has taken over: its remaining finger draws and moves
    /// nothing more.
    @State private var zugStart: CGPoint?
    @State private var verworfen: CGPoint?

    static let raum = "bildeditor.leinwand"

    var body: some View {
        GeometryReader { geo in
            let lage = modell.lage(in: geo.size)
            let geometrie = modell.geometrie(lage)
            let ebenen = modell.anzeigeEbenen
            ZStack(alignment: .topLeading) {
                if let basis = modell.basisbild {
                    Image(decorative: basis, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: lage.width, height: lage.height)
                        .offset(x: lage.minX, y: lage.minY)
                        .accessibilityHidden(true)
                }
                Canvas { kontext, _ in
                    kontext.clip(to: Path(lage))
                    kontext.withCGContext { cg in
                        cg.translateBy(x: lage.minX, y: lage.minY)
                        BildRender.zeichne(ebenen, in: cg, geometrie: geometrie)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                if modell.imZuschnitt {
                    BildEditorZuschnittRahmen(modell: modell, lage: lage)
                } else {
                    BildEditorEbenenGriffe(modell: modell, lage: lage, geometrie: geometrie)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .coordinateSpace(.named(Self.raum))
            .gesture(zug(lage), including: modell.imZuschnitt || modell.tipptText ? .subviews : .all)
            .simultaneousGesture(kneifen, including: modell.imZuschnitt || modell.tipptText ? .subviews : .all)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(modell.anzeige.beschreibung)
            .accessibilityIdentifier("bildeditor.leinwand")
        }
        .task(id: modell.basisSchluessel) { await modell.basisAktualisieren() }
    }

    private func zug(_ lage: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.raum))
            .onChanged { wert in
                zugStart = wert.startLocation
                if kneift, !kneifAktiv { kneifEnde() }
                guard !kneift, verworfen != wert.startLocation else { return }
                let geometrie = modell.geometrie(lage)
                func normiert(_ punkt: CGPoint) -> CGPoint {
                    geometrie.normiert(CGPoint(x: punkt.x - lage.minX, y: punkt.y - lage.minY))
                }
                if art == .keiner {
                    if modell.stiftAktiv {
                        art = .strich
                        modell.strichBeginn(normiert(wert.startLocation))
                    } else {
                        let vorher = modell.auswahl
                        let toleranz = geometrie.massstab > 0 ? 10 / geometrie.massstab : 0
                        if let id = modell.waehle(bei: normiert(wert.startLocation), toleranz: toleranz) {
                            art = .ebene
                            warGewaehlt = vorher == id
                            modell.zugBeginn()
                        } else {
                            art = .schwenk
                            schwenkStart = modell.schwenk
                        }
                    }
                }
                switch art {
                case .strich:
                    modell.strichWeiter(normiert(wert.location))
                case .ebene:
                    if hypot(wert.translation.width, wert.translation.height) > 3 {
                        modell.bewege(um: geometrie.normiert(versatz: wert.translation))
                    }
                case .schwenk:
                    if modell.zoom > 1 {
                        modell.schwenk = CGSize(width: schwenkStart.width + wert.translation.width,
                                                height: schwenkStart.height + wert.translation.height)
                    }
                case .keiner:
                    break
                }
            }
            .onEnded { wert in
                defer { art = .keiner }
                guard !kneift, verworfen != wert.startLocation else { return }
                switch art {
                case .strich:
                    modell.strichEnde()
                case .ebene:
                    let bewegt = hypot(wert.translation.width, wert.translation.height) > 3
                    modell.zugEnde()
                    // A tap on a text that was already selected opens it for typing.
                    if !bewegt, warGewaehlt, let id = modell.auswahl { modell.bearbeite(id) }
                case .schwenk, .keiner:
                    break
                }
            }
    }

    private var kneifen: some Gesture {
        MagnifyGesture().simultaneously(with: RotateGesture())
            .updating($kneifAktiv) { _, aktiv, _ in aktiv = true }
            .onChanged { wert in
                if !kneift {
                    kneift = true
                    verworfen = zugStart
                    // The first finger's stroke or drag was the start of this pinch.
                    modell.gesteAbbrechen()
                    art = .keiner
                    zoomStart = modell.zoom
                    formt = modell.auswahl != nil && !modell.stiftAktiv
                    if formt { modell.zugBeginn() }
                }
                let faktor = wert.first?.magnification ?? 1
                if formt {
                    modell.forme(faktor: faktor, winkel: wert.second?.rotation.radians ?? 0)
                } else {
                    modell.setzeZoom(zoomStart * faktor)
                }
            }
            .onEnded { _ in kneifEnde() }
    }

    private func kneifEnde() {
        if formt { modell.zugEnde() }
        formt = false
        kneift = false
    }
}

/// Selection frame, handles and the VoiceOver elements of the text and sticker layers.
struct BildEditorEbenenGriffe: View {
    @Bindable var modell: BildEditorModell
    let lage: CGRect
    let geometrie: BildGeometrie

    @State private var formStart: CGPoint?

    private struct Rahmen {
        let mitte: CGPoint
        let groesse: CGSize
        let winkel: Double

        func ecke(_ x: CGFloat, _ y: CGFloat, abstand: CGFloat = 0) -> CGPoint {
            let lokalX = x * (groesse.width / 2 + abstand), lokalY = y * (groesse.height / 2 + abstand)
            return CGPoint(x: mitte.x + lokalX * cos(winkel) - lokalY * sin(winkel),
                           y: mitte.y + lokalX * sin(winkel) + lokalY * cos(winkel))
        }
    }

    private func rahmen(_ text: TextEbene) -> Rahmen {
        let punkt = geometrie.ziel(text.mitte)
        let groesse = TextMass.groesse(text, quellgroesse: modell.quellgroesse)
        return Rahmen(mitte: CGPoint(x: punkt.x + lage.minX, y: punkt.y + lage.minY),
                      groesse: CGSize(width: groesse.width * geometrie.massstab + 10,
                                      height: groesse.height * geometrie.massstab + 10),
                      winkel: text.winkel + modell.anzeige.drehung.winkel)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(modell.anzeige.ebenen) { ebene in
                if let text = ebene.text, text.id != modell.auswahl || modell.tipptText {
                    bedienelement(ebene, text: text, rahmen: rahmen(text))
                }
            }
            if !modell.tipptText, let ebene = modell.gewaehlt, let text = ebene.text {
                auswahl(ebene, text: text, rahmen: rahmen(text))
            }
        }
    }

    /// Invisible to the eye and to touch, a full element for VoiceOver: everything except free drawing works
    /// without a gesture.
    private func bedienelement(_ ebene: BildEbene, text: TextEbene, rahmen: Rahmen) -> some View {
        Color.clear
            .frame(width: max(rahmen.groesse.width, 24), height: max(rahmen.groesse.height, 24))
            .rotationEffect(.radians(rahmen.winkel))
            .position(rahmen.mitte)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel(ebene.istEmoji ? "Emoji \(text.inhalt)" : "Text: \(text.inhalt)")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("bildeditor.ebene")
            .accessibilityAction { modell.auswahl = text.id }
            .accessibilityActions { aktionen(ebene, text: text) }
    }

    @ViewBuilder
    private func aktionen(_ ebene: BildEbene, text: TextEbene) -> some View {
        if !ebene.istEmoji { Button("Bearbeiten") { modell.bearbeite(text.id) } }
        Button("Löschen") { modell.loesche(text.id) }
        Button("Nach links verschieben") { modell.schiebe(text.id, x: -0.05, y: 0) }
        Button("Nach rechts verschieben") { modell.schiebe(text.id, x: 0.05, y: 0) }
        Button("Nach oben verschieben") { modell.schiebe(text.id, x: 0, y: -0.05) }
        Button("Nach unten verschieben") { modell.schiebe(text.id, x: 0, y: 0.05) }
        Button("Größer") { modell.aendere(text.id) { $0.hoehe *= 1.25 } }
        Button("Kleiner") { modell.aendere(text.id) { $0.hoehe /= 1.25 } }
        Button("Nach vorn") { modell.nachVorn(text.id) }
        Button("Nach hinten") { modell.nachHinten(text.id) }
    }

    private func auswahl(_ ebene: BildEbene, text: TextEbene, rahmen: Rahmen) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 4)
                .stroke(.white, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .shadow(color: .black.opacity(0.6), radius: 1)
                .frame(width: rahmen.groesse.width, height: rahmen.groesse.height)
                .rotationEffect(.radians(rahmen.winkel))
                .position(rahmen.mitte)
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityLabel((ebene.istEmoji ? "Emoji \(text.inhalt)" : "Text: \(text.inhalt)") + ", ausgewählt")
                .accessibilityIdentifier("bildeditor.ebene.gewaehlt")
                .accessibilityActions { aktionen(ebene, text: text) }
            Button { modell.loesche(text.id) } label: { griff("xmark") }
                .buttonStyle(.plain)
                .position(rahmen.ecke(-1, -1, abstand: 8))
                .accessibilityLabel("Löschen")
                .accessibilityIdentifier("bildeditor.ebene.loeschen")
            Menu {
                if !ebene.istEmoji { Button("Bearbeiten") { modell.bearbeite(text.id) } }
                Button("Duplizieren") { modell.dupliziere(text.id) }
                Button("Nach vorn") { modell.nachVorn(text.id) }
                Button("Nach hinten") { modell.nachHinten(text.id) }
                Button("Löschen", role: .destructive) { modell.loesche(text.id) }
            } label: { griff("ellipsis") }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .position(rahmen.ecke(1, -1, abstand: 8))
                .accessibilityLabel("Weitere Aktionen")
                .accessibilityIdentifier("bildeditor.ebene.menue")
            griff("arrow.up.left.and.arrow.down.right")
                .position(rahmen.ecke(1, 1, abstand: 8))
                .gesture(formen(rahmen))
                .accessibilityLabel("Größe und Drehung")
                .accessibilityHint("Ziehen ändert Größe und Winkel")
                .accessibilityIdentifier("bildeditor.ebene.formen")
        }
    }

    private func griff(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.black)
            .frame(width: 24, height: 24)
            .background(.white, in: Circle())
            .shadow(color: .black.opacity(0.5), radius: 2)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    /// The corner handle scales and turns at once: its distance from the centre is the size, its direction the angle.
    private func formen(_ rahmen: Rahmen) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(BildEditorLeinwand.raum))
            .onChanged { wert in
                if formStart == nil {
                    formStart = rahmen.mitte
                    modell.zugBeginn()
                }
                guard let mitte = formStart else { return }
                let anfang = CGPoint(x: wert.startLocation.x - mitte.x, y: wert.startLocation.y - mitte.y)
                let jetzt = CGPoint(x: wert.location.x - mitte.x, y: wert.location.y - mitte.y)
                let laenge = hypot(anfang.x, anfang.y)
                guard laenge > 1 else { return }
                modell.forme(faktor: hypot(jetzt.x, jetzt.y) / laenge,
                             winkel: atan2(jetzt.y, jetzt.x) - atan2(anfang.y, anfang.x))
            }
            .onEnded { _ in
                formStart = nil
                modell.zugEnde()
            }
    }
}
