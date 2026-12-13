import MNCore
import Observation
import SwiftUI

/// What „Fertig“ hands back.
enum BildEditorErgebnis {
    /// Nothing changed since the editor opened.
    case unveraendert
    /// Every edit was taken back: the caller returns to the original file.
    case original
    /// A new file in the editor's own temporary folder, with the layers for a later re-edit.
    case bearbeitet(URL, BildBearbeitung)
}

enum BildSeitenverhaeltnis: String, CaseIterable, Identifiable {
    case frei = "Frei", original = "Original", quadrat = "Quadrat", vierDrei = "4:3", sechzehnNeun = "16:9"

    var id: String { rawValue }

    /// Width to height in pixels of the turned picture; nil = free.
    func wert(gedreht: CGSize) -> Double? {
        switch self {
        case .frei: nil
        case .original: gedreht.height > 0 ? gedreht.width / gedreht.height : nil
        case .quadrat: 1
        case .vierDrei: 4.0 / 3.0
        case .sechzehnNeun: 16.0 / 9.0
        }
    }
}

/// State of one editor session: tool, selection, history and export. The picture itself is never changed; every
/// step is a new `BildBearbeitung` value.
@MainActor
@Observable
final class BildEditorModell {
    let quelle: CGImage
    let quellgroesse: CGSize
    let originalname: String?
    private let start: BildBearbeitung

    private(set) var verlauf: BildVerlauf
    var stiftAktiv = false
    var farbe = EditorFarbe.rot
    var staerke = StrichStaerke.mittel
    var textStil = TextStil.ohneFlaeche
    var auswahl: UUID?
    /// The stroke under the finger; not yet part of the history.
    private(set) var laufend: Strich?
    /// Intermediate state while a layer is dragged, scaled or turned.
    private(set) var ziehen: BildBearbeitung?
    private var ziehStart: TextEbene?
    /// Draft of the crop mode; nil outside of it.
    var zuschnitt: BildBearbeitung?
    var seitenverhaeltnis = BildSeitenverhaeltnis.frei
    /// The text being typed: a new one or a copy of an existing layer.
    private(set) var textEntwurf: TextEbene?
    var eingabe = ""
    var zoom: CGFloat = 1
    var schwenk: CGSize = .zero
    private(set) var exportiert = false
    var exportFehler = false
    private(set) var basis: (schluessel: BasisSchluessel, bild: CGImage)?

    struct BasisSchluessel: Hashable {
        let drehung: Vierteldrehung
        let x, y, breite, hoehe: Double

        init(_ bearbeitung: BildBearbeitung) {
            drehung = bearbeitung.drehung
            x = bearbeitung.zuschnitt.minX
            y = bearbeitung.zuschnitt.minY
            breite = bearbeitung.zuschnitt.width
            hoehe = bearbeitung.zuschnitt.height
        }
    }

    init(quelle: CGImage, originalname: String?, start: BildBearbeitung = BildBearbeitung()) {
        self.quelle = quelle
        quellgroesse = CGSize(width: quelle.width, height: quelle.height)
        self.originalname = originalname
        self.start = start
        verlauf = BildVerlauf(start)
    }

    // MARK: State for the views

    var stand: BildBearbeitung { verlauf.stand }
    var imZuschnitt: Bool { zuschnitt != nil }
    var tipptText: Bool { textEntwurf != nil }
    var hatAenderungen: Bool { stand != start }

    /// What the canvas shows: the crop mode shows the whole turned picture, a drag its intermediate state.
    var anzeige: BildBearbeitung {
        if var entwurf = zuschnitt {
            entwurf.zuschnitt = BildBearbeitung.einheit
            return entwurf
        }
        return ziehen ?? stand
    }

    /// Layers for the live canvas: without the text being typed, with the running stroke.
    var anzeigeEbenen: [BildEbene] {
        var ebenen = anzeige.ebenen.filter { $0.id != textEntwurf?.id }
        if let laufend { ebenen.append(.strich(laufend)) }
        return ebenen
    }

    var basisSchluessel: BasisSchluessel { BasisSchluessel(anzeige) }

    var basisbild: CGImage? { basis?.schluessel == basisSchluessel ? basis?.bild : nil }

    var gewaehlt: BildEbene? { auswahl.flatMap { anzeige.ebene($0) } }

    /// Renders the turned and cropped picture without layers, at screen size. Called when turn or crop change.
    func basisAktualisieren() async {
        let schluessel = basisSchluessel
        var bearbeitung = anzeige
        bearbeitung.ebenen = []
        let quelle = quelle
        let bild = await Task.detached(priority: .userInitiated) {
            BildRender.rendern(quelle: quelle, bearbeitung: bearbeitung, maxKante: 2048, ebenen: false)
        }.value
        guard let bild, schluessel == basisSchluessel else { return }
        basis = (schluessel, bild)
    }

    /// Where the picture sits in a viewport: fitted, then zoomed and panned.
    func lage(in flaeche: CGSize) -> CGRect {
        let bild = BildGeometrie(quellgroesse: quellgroesse, bearbeitung: anzeige, zielgroesse: .zero).ausschnittgroesse
        guard bild.width > 0, bild.height > 0, flaeche.width > 0, flaeche.height > 0 else { return .zero }
        // The crop frame keeps a margin, so its corner handles stay whole and reachable at the edges.
        let rand: CGFloat = imZuschnitt ? 22 : 0
        let platz = CGSize(width: max(1, flaeche.width - 2 * rand), height: max(1, flaeche.height - 2 * rand))
        let faktor = min(platz.width / bild.width, platz.height / bild.height) * (imZuschnitt ? 1 : zoom)
        let groesse = CGSize(width: bild.width * faktor, height: bild.height * faktor)
        let versatz = imZuschnitt ? CGSize.zero : begrenzt(schwenk, groesse: groesse, flaeche: flaeche)
        return CGRect(x: (flaeche.width - groesse.width) / 2 + versatz.width,
                      y: (flaeche.height - groesse.height) / 2 + versatz.height,
                      width: groesse.width, height: groesse.height)
    }

    private func begrenzt(_ versatz: CGSize, groesse: CGSize, flaeche: CGSize) -> CGSize {
        let x = max(0, (groesse.width - flaeche.width) / 2), y = max(0, (groesse.height - flaeche.height) / 2)
        return CGSize(width: min(max(versatz.width, -x), x), height: min(max(versatz.height, -y), y))
    }

    func geometrie(_ lage: CGRect) -> BildGeometrie {
        BildGeometrie(quellgroesse: quellgroesse, bearbeitung: anzeige, zielgroesse: lage.size)
    }

    func setzeZoom(_ wert: CGFloat) {
        zoom = min(max(wert, 1), 8)
        if zoom == 1 { schwenk = .zero }
    }

    // MARK: Drawing

    func strichBeginn(_ punkt: CGPoint) {
        auswahl = nil
        laufend = Strich(farbe: farbe, staerke: staerke.rawValue, punkte: [punkt])
    }

    func strichWeiter(_ punkt: CGPoint) {
        laufend?.punkte.append(punkt)
    }

    func strichEnde() {
        guard let strich = laufend else { return }
        laufend = nil
        var neu = stand
        neu.ebenen.append(.strich(strich))
        verlauf.ausfuehren(neu)
    }

    /// A second finger arrived: the stroke or drag in progress was the beginning of a pinch, not a move.
    func gesteAbbrechen() {
        laufend = nil
        ziehen = nil
        ziehStart = nil
    }

    // MARK: Layers

    @discardableResult
    func waehle(bei punkt: CGPoint, toleranz: CGFloat) -> UUID? {
        auswahl = anzeige.ebene(bei: punkt, quellgroesse: quellgroesse, toleranz: toleranz)?.id
        return auswahl
    }

    func zugBeginn() {
        ziehStart = gewaehlt?.text
    }

    /// Moves the selected layer by a normalised offset from where the drag began.
    func bewege(um versatz: CGSize) {
        guard var text = ziehStart, let ebene = stand.ebene(text.id) else { return }
        text.mitte = CGPoint(x: min(max(text.mitte.x + versatz.width, 0), 1),
                             y: min(max(text.mitte.y + versatz.height, 0), 1))
        zwischenstand(ebene.mit(text))
    }

    /// Scales and turns the selected layer relative to where the gesture began.
    func forme(faktor: CGFloat, winkel: Double) {
        guard var text = ziehStart, let ebene = stand.ebene(text.id) else { return }
        text.hoehe = min(max(text.hoehe * Double(faktor), TextEbene.kleinsteHoehe), TextEbene.groessteHoehe)
        text.winkel += winkel
        zwischenstand(ebene.mit(text))
    }

    private func zwischenstand(_ ebene: BildEbene) {
        var neu = stand
        neu.ersetze(ebene)
        ziehen = neu
    }

    func zugEnde() {
        if let ziehen { verlauf.ausfuehren(ziehen) }
        ziehen = nil
        ziehStart = nil
    }

    /// One finished change of the selected layer, for keys and VoiceOver actions.
    func aendere(_ id: UUID, _ aenderung: (inout TextEbene) -> Void) {
        guard let ebene = stand.ebene(id), var text = ebene.text else { return }
        aenderung(&text)
        text.mitte = CGPoint(x: min(max(text.mitte.x, 0), 1), y: min(max(text.mitte.y, 0), 1))
        text.hoehe = min(max(text.hoehe, TextEbene.kleinsteHoehe), TextEbene.groessteHoehe)
        var neu = stand
        neu.ersetze(ebene.mit(text))
        verlauf.ausfuehren(neu)
    }

    /// Moves a layer by screen directions, whatever the picture's turn.
    func schiebe(_ id: UUID, x: Double, y: Double) {
        let null = stand.drehung.zurueck(.zero), ziel = stand.drehung.zurueck(CGPoint(x: x, y: y))
        aendere(id) { $0.mitte = CGPoint(x: $0.mitte.x + ziel.x - null.x, y: $0.mitte.y + ziel.y - null.y) }
    }

    func loesche(_ id: UUID) {
        var neu = stand
        neu.entferne(id)
        verlauf.ausfuehren(neu)
        if auswahl == id { auswahl = nil }
    }

    func nachVorn(_ id: UUID) {
        var neu = stand
        neu.nachVorn(id)
        verlauf.ausfuehren(neu)
    }

    func nachHinten(_ id: UUID) {
        var neu = stand
        neu.nachHinten(id)
        verlauf.ausfuehren(neu)
    }

    func dupliziere(_ id: UUID) {
        guard let ebene = stand.ebene(id), let text = ebene.text else { return }
        let kopie = TextEbene(inhalt: text.inhalt, farbe: text.farbe, stil: text.stil,
                              mitte: CGPoint(x: min(text.mitte.x + 0.04, 1), y: min(text.mitte.y + 0.04, 1)),
                              hoehe: text.hoehe, winkel: text.winkel)
        var neu = stand
        neu.ebenen.append(ebene.mit(kopie))
        verlauf.ausfuehren(neu)
        auswahl = kopie.id
    }

    /// The middle of what is visible, normalised in the original; new layers appear there, upright on screen.
    private var sichtmitte: CGPoint {
        stand.drehung.zurueck(CGPoint(x: stand.zuschnitt.midX, y: stand.zuschnitt.midY))
    }

    private var aufrecht: Double { -stand.drehung.winkel }

    /// New layers are sized against what is visible, so a sticker on a small crop is not larger than the crop.
    private func hoehe(_ anteil: Double) -> Double {
        let sicht = BildGeometrie(quellgroesse: quellgroesse, bearbeitung: stand, zielgroesse: .zero).ausschnittgroesse
        let kurz = min(quellgroesse.width, quellgroesse.height)
        guard kurz > 0 else { return anteil }
        return min(max(anteil * min(sicht.width, sicht.height) / kurz, TextEbene.kleinsteHoehe), TextEbene.groessteHoehe)
    }

    func emoji(_ zeichen: String) {
        let ebene = TextEbene(inhalt: zeichen, mitte: sichtmitte, hoehe: hoehe(0.22), winkel: aufrecht)
        var neu = stand
        neu.ebenen.append(.emoji(ebene))
        verlauf.ausfuehren(neu)
        stiftAktiv = false
        auswahl = ebene.id
    }

    // MARK: Text

    func neuerText() {
        stiftAktiv = false
        auswahl = nil
        eingabe = ""
        textEntwurf = TextEbene(inhalt: "", farbe: farbe, stil: textStil, mitte: sichtmitte, hoehe: hoehe(0.08),
                                winkel: aufrecht)
    }

    func bearbeite(_ id: UUID) {
        guard case .text(let text) = stand.ebene(id) else { return }
        stiftAktiv = false
        farbe = text.farbe
        textStil = text.stil
        eingabe = text.inhalt
        textEntwurf = text
    }

    /// Ends typing. An empty text is dropped; removing an existing one is a single undo step.
    func textFertig() {
        guard var text = textEntwurf else { return }
        textEntwurf = nil
        text.inhalt = eingabe.trimmingCharacters(in: .whitespacesAndNewlines)
        text.farbe = farbe
        text.stil = textStil
        eingabe = ""
        var neu = stand
        let vorhanden = neu.ebene(text.id) != nil
        if text.inhalt.isEmpty {
            neu.entferne(text.id)
            auswahl = nil
        } else if vorhanden {
            neu.ersetze(.text(text))
            auswahl = text.id
        } else {
            neu.ebenen.append(.text(text))
            auswahl = text.id
        }
        verlauf.ausfuehren(neu)
    }

    /// A colour or style chosen in the bar also restyles the selected text.
    func stilUebernehmen() {
        guard !tipptText, let id = auswahl, case .text = stand.ebene(id) else { return }
        aendere(id) { text in
            text.farbe = farbe
            text.stil = textStil
        }
    }

    // MARK: Crop

    func zuschnittBeginn() {
        stiftAktiv = false
        auswahl = nil
        seitenverhaeltnis = .frei
        zuschnitt = stand
    }

    func zuschnittUebernehmen() {
        guard let entwurf = zuschnitt else { return }
        zuschnitt = nil
        setzeZoom(1)
        verlauf.ausfuehren(entwurf)
    }

    func zuschnittAbbrechen() {
        zuschnitt = nil
    }

    func zuschnittDrehen() {
        zuschnitt?.dreheLinks()
    }

    func zuschnittZuruecksetzen() {
        seitenverhaeltnis = .frei
        zuschnitt?.drehung = .null
        zuschnitt?.zuschnitt = BildBearbeitung.einheit
    }

    var gedrehteGroesse: CGSize {
        BildGeometrie(quellgroesse: quellgroesse, bearbeitung: anzeige, zielgroesse: .zero).gedrehteGroesse
    }

    func setze(_ verhaeltnis: BildSeitenverhaeltnis) {
        seitenverhaeltnis = verhaeltnis
        guard let wert = verhaeltnis.wert(gedreht: gedrehteGroesse) else { return }
        zuschnitt?.zuschnitt = BildBearbeitung.zuschnitt(seitenverhaeltnis: wert, in: gedrehteGroesse)
    }

    // MARK: History and export

    var kannRueckgaengig: Bool { verlauf.kannRueckgaengig && !imZuschnitt && !tipptText }
    var kannWiederholen: Bool { verlauf.kannWiederholen && !imZuschnitt && !tipptText }

    func rueckgaengig() {
        guard kannRueckgaengig else { return }
        verlauf.rueckgaengig()
        auswahlPruefen()
    }

    func wiederholen() {
        guard kannWiederholen else { return }
        verlauf.wiederholen()
        auswahlPruefen()
    }

    private func auswahlPruefen() {
        if let auswahl, stand.ebene(auswahl) == nil { self.auswahl = nil }
    }

    /// Renders and writes off the main thread. On failure the layers stay and `exportFehler` asks to retry.
    func fertig() async -> BildEditorErgebnis? {
        guard !exportiert else { return nil }
        switch stand.ausgang(seit: start) {
        case .unveraendert: return .unveraendert
        case .original: return .original
        case .export: break
        }
        exportiert = true
        defer { exportiert = false }
        let quelle = quelle, bearbeitung = stand, name = originalname
        let url = await Task.detached(priority: .userInitiated) { () -> URL? in
            guard let bild = BildRender.rendern(quelle: quelle, bearbeitung: bearbeitung) else { return nil }
            return try? BildExport.schreiben(bild, original: name)
        }.value
        guard let url else {
            exportFehler = true
            return nil
        }
        return .bearbeitet(url, bearbeitung)
    }
}

extension EditorFarbe {
    var farbe: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: 1) }
}
