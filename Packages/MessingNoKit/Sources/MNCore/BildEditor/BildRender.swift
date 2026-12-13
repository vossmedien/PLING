import CoreGraphics
import CoreText
import Foundation

/// Text and sticker measures in source pixels. One formula for the live canvas, hit testing and the export.
public enum TextMass {
    struct Satz {
        let zeilen: [(zeile: CTLine, breite: CGFloat)]
        let aufstieg: CGFloat
        let zeilenhoehe: CGFloat
        let rand: CGSize
        let groesse: CGSize
        let schriftgroesse: CGFloat
    }

    static func schrift(_ groesse: CGFloat) -> CTFont {
        CTFontCreateUIFontForLanguage(.emphasizedSystem, groesse, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, groesse, nil)
    }

    static func satz(_ text: TextEbene, kurzeKante: CGFloat, farbe: CGColor? = nil) -> Satz {
        let schriftgroesse = max(1, CGFloat(text.hoehe) * kurzeKante)
        let font = schrift(schriftgroesse)
        var attribute: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font]
        if let farbe { attribute[NSAttributedString.Key(kCTForegroundColorAttributeName as String)] = farbe }
        let zeilen = text.inhalt.split(separator: "\n", omittingEmptySubsequences: false).map { teil in
            let zeile = CTLineCreateWithAttributedString(NSAttributedString(string: String(teil), attributes: attribute))
            return (zeile: zeile, breite: CGFloat(CTLineGetTypographicBounds(zeile, nil, nil, nil)))
        }
        let aufstieg = CTFontGetAscent(font)
        let zeilenhoehe = aufstieg + CTFontGetDescent(font) + CTFontGetLeading(font)
        let rand = text.stil == .mitFlaeche
            ? CGSize(width: schriftgroesse * 0.35, height: schriftgroesse * 0.18) : .zero
        let breite = max(zeilen.map(\.breite).max() ?? 0, schriftgroesse * 0.5)
        let groesse = CGSize(width: breite + 2 * rand.width,
                             height: CGFloat(max(zeilen.count, 1)) * zeilenhoehe + 2 * rand.height)
        return Satz(zeilen: zeilen, aufstieg: aufstieg, zeilenhoehe: zeilenhoehe, rand: rand, groesse: groesse,
                    schriftgroesse: schriftgroesse)
    }

    /// Unrotated size of the layer in source pixels.
    public static func groesse(_ text: TextEbene, quellgroesse: CGSize) -> CGSize {
        satz(text, kurzeKante: min(quellgroesse.width, quellgroesse.height)).groesse
    }

    /// Whether a normalised point of the original lies on the layer's turned rectangle.
    public static func enthaelt(_ text: TextEbene, punkt: CGPoint, quellgroesse: CGSize, toleranz: CGFloat = 0) -> Bool {
        let groesse = groesse(text, quellgroesse: quellgroesse)
        let dx = (punkt.x - text.mitte.x) * quellgroesse.width
        let dy = (punkt.y - text.mitte.y) * quellgroesse.height
        let lokalX = dx * cos(-text.winkel) - dy * sin(-text.winkel)
        let lokalY = dx * sin(-text.winkel) + dy * cos(-text.winkel)
        return abs(lokalX) <= groesse.width / 2 + toleranz && abs(lokalY) <= groesse.height / 2 + toleranz
    }
}

public extension BildBearbeitung {
    /// The topmost text or sticker under a normalised point. Strokes are not selectable.
    func ebene(bei punkt: CGPoint, quellgroesse: CGSize, toleranz: CGFloat = 0) -> BildEbene? {
        ebenen.last { ebene in
            guard let text = ebene.text else { return false }
            return TextMass.enthaelt(text, punkt: punkt, quellgroesse: quellgroesse, toleranz: toleranz)
        }
    }
}

public enum BildRender {
    public static let maxKante = 4096

    /// Pixel size of the result: turned, cropped, never larger than `maxKante` and never scaled up.
    public static func ausgabegroesse(quellgroesse: CGSize, bearbeitung: BildBearbeitung,
                                      maxKante: Int = maxKante) -> (breite: Int, hoehe: Int) {
        let geometrie = BildGeometrie(quellgroesse: quellgroesse, bearbeitung: bearbeitung, zielgroesse: .zero)
        let ausschnitt = geometrie.ausschnittgroesse
        let laengste = max(ausschnitt.width, ausschnitt.height)
        let faktor = laengste > CGFloat(maxKante) ? CGFloat(maxKante) / laengste : 1
        return (max(1, Int((ausschnitt.width * faktor).rounded())), max(1, Int((ausschnitt.height * faktor).rounded())))
    }

    /// Draws the layers into a y-down context whose units are the geometry's target units.
    public static func zeichne(_ ebenen: [BildEbene], in kontext: CGContext, geometrie: BildGeometrie) {
        let quelle = geometrie.quellgroesse
        let kurz = geometrie.kurzeKante
        kontext.saveGState()
        kontext.concatenate(geometrie.transform)
        for ebene in ebenen {
            switch ebene {
            case .strich(let strich):
                let punkte = strich.punkte.map { CGPoint(x: $0.x * quelle.width, y: $0.y * quelle.height) }
                kontext.addPath(StrichPfad.pfad(punkte, mindestabstand: kurz * 0.001))
                kontext.setStrokeColor(strich.farbe.cgFarbe)
                kontext.setLineWidth(max(1, CGFloat(strich.staerke) * kurz))
                kontext.setLineCap(.round)
                kontext.setLineJoin(.round)
                kontext.strokePath()
            case .text(let text), .emoji(let text):
                zeichne(text, in: kontext, quellgroesse: quelle)
            }
        }
        kontext.restoreGState()
    }

    private static func zeichne(_ text: TextEbene, in kontext: CGContext, quellgroesse: CGSize) {
        let schriftfarbe = text.stil == .mitFlaeche ? text.farbe.kontrast.cgFarbe : text.farbe.cgFarbe
        let satz = TextMass.satz(text, kurzeKante: min(quellgroesse.width, quellgroesse.height), farbe: schriftfarbe)
        kontext.saveGState()
        kontext.translateBy(x: text.mitte.x * quellgroesse.width, y: text.mitte.y * quellgroesse.height)
        kontext.rotate(by: text.winkel)
        let rahmen = CGRect(x: -satz.groesse.width / 2, y: -satz.groesse.height / 2,
                            width: satz.groesse.width, height: satz.groesse.height)
        if text.stil == .mitFlaeche {
            let radius = min(satz.schriftgroesse * 0.3, rahmen.height / 2, rahmen.width / 2)
            kontext.addPath(CGPath(roundedRect: rahmen, cornerWidth: radius, cornerHeight: radius, transform: nil))
            kontext.setFillColor(text.farbe.cgFarbe)
            kontext.fillPath()
        }
        // CoreText draws y-up.
        kontext.scaleBy(x: 1, y: -1)
        kontext.textMatrix = .identity
        for (index, eintrag) in satz.zeilen.enumerated() {
            let grundlinie = satz.groesse.height / 2 - satz.rand.height - satz.aufstieg
                - CGFloat(index) * satz.zeilenhoehe
            kontext.textPosition = CGPoint(x: -eintrag.breite / 2, y: grundlinie)
            CTLineDraw(eintrag.zeile, kontext)
        }
        kontext.restoreGState()
    }

    /// The finished picture. `ebenen: false` gives only the turned and cropped base, which the editor shows under its
    /// live canvas. Call off the main thread.
    public static func rendern(quelle: CGImage, bearbeitung: BildBearbeitung, maxKante: Int = maxKante,
                               ebenen: Bool = true) -> CGImage? {
        let quellgroesse = CGSize(width: quelle.width, height: quelle.height)
        let ziel = ausgabegroesse(quellgroesse: quellgroesse, bearbeitung: bearbeitung, maxKante: maxKante)
        let alpha = hatAlpha(quelle)
        var farbraum = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        if let eigener = quelle.colorSpace, eigener.model == .rgb, eigener.supportsOutput { farbraum = eigener }
        let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let kontext = CGContext(data: nil, width: ziel.breite, height: ziel.hoehe, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: farbraum, bitmapInfo: info) else { return nil }
        kontext.interpolationQuality = .high
        // Everything below works y-down, like the screen.
        kontext.translateBy(x: 0, y: CGFloat(ziel.hoehe))
        kontext.scaleBy(x: 1, y: -1)
        let geometrie = BildGeometrie(quellgroesse: quellgroesse, bearbeitung: bearbeitung,
                                      zielgroesse: CGSize(width: ziel.breite, height: ziel.hoehe))
        // The target is rounded per axis, the mapping uses one factor: stretch the rest of a pixel away, so no
        // unpainted line stays at the right or lower edge.
        let gezeichnet = CGSize(width: geometrie.ausschnittgroesse.width * geometrie.massstab,
                                height: geometrie.ausschnittgroesse.height * geometrie.massstab)
        if gezeichnet.width > 0, gezeichnet.height > 0 {
            kontext.scaleBy(x: CGFloat(ziel.breite) / gezeichnet.width, y: CGFloat(ziel.hoehe) / gezeichnet.height)
        }
        kontext.saveGState()
        kontext.concatenate(geometrie.transform)
        kontext.translateBy(x: 0, y: quellgroesse.height)
        kontext.scaleBy(x: 1, y: -1)
        kontext.draw(quelle, in: CGRect(origin: .zero, size: quellgroesse))
        kontext.restoreGState()
        if ebenen { zeichne(bearbeitung.ebenen, in: kontext, geometrie: geometrie) }
        return kontext.makeImage()
    }

    public static func hatAlpha(_ bild: CGImage) -> Bool {
        switch bild.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }

    /// true when a pixel really is see-through. An alpha channel alone (many screenshots and exports have one) does
    /// not make a picture a PNG. Layouts this does not read count as transparent, so nothing is flattened by mistake.
    public static func istDurchsichtig(_ bild: CGImage) -> Bool {
        guard hatAlpha(bild) else { return false }
        guard bild.bitsPerComponent == 8, bild.bitsPerPixel == 32, let daten = bild.dataProvider?.data,
              let bytes = CFDataGetBytePtr(daten) else { return true }
        var versatz: Int
        switch bild.alphaInfo {
        case .premultipliedLast, .last: versatz = 3
        case .premultipliedFirst, .first: versatz = 0
        default: return true
        }
        let folge = bild.bitmapInfo.intersection(.byteOrderMask)
        if folge == .byteOrder32Little {
            versatz = 3 - versatz
        } else if folge != .byteOrder32Big, !folge.isEmpty {
            return true
        }
        let zeile = bild.bytesPerRow
        guard bild.width > 0, bild.height > 0,
              CFDataGetLength(daten) >= zeile * (bild.height - 1) + bild.width * 4 else { return true }
        for y in 0..<bild.height {
            let anfang = bytes + y * zeile + versatz
            for x in 0..<bild.width where anfang[x * 4] != 255 { return true }
        }
        return false
    }
}
