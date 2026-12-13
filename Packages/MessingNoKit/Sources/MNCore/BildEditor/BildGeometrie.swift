import CoreGraphics
import Foundation

/// Maps the upright original (pixels, y down) into a target area that shows the turned and cropped picture. The live
/// canvas and the export use the same mapping, so what is drawn on screen is what is written to the file.
public struct BildGeometrie: Sendable {
    public let quellgroesse: CGSize
    public let drehung: Vierteldrehung
    public let zuschnitt: CGRect
    public let zielgroesse: CGSize

    public init(quellgroesse: CGSize, drehung: Vierteldrehung, zuschnitt: CGRect, zielgroesse: CGSize) {
        self.quellgroesse = quellgroesse
        self.drehung = drehung
        self.zuschnitt = zuschnitt
        self.zielgroesse = zielgroesse
    }

    public init(quellgroesse: CGSize, bearbeitung: BildBearbeitung, zielgroesse: CGSize) {
        self.init(quellgroesse: quellgroesse, drehung: bearbeitung.drehung, zuschnitt: bearbeitung.zuschnitt,
                  zielgroesse: zielgroesse)
    }

    /// Size of the turned, uncropped picture in source pixels.
    public var gedrehteGroesse: CGSize {
        drehung.vertauschtSeiten ? CGSize(width: quellgroesse.height, height: quellgroesse.width) : quellgroesse
    }

    /// Size of the turned and cropped picture in source pixels.
    public var ausschnittgroesse: CGSize {
        CGSize(width: gedrehteGroesse.width * zuschnitt.width, height: gedrehteGroesse.height * zuschnitt.height)
    }

    /// Target units per source pixel.
    public var massstab: CGFloat {
        let ausschnitt = ausschnittgroesse
        guard ausschnitt.width > 0, ausschnitt.height > 0 else { return 1 }
        return min(zielgroesse.width / ausschnitt.width, zielgroesse.height / ausschnitt.height)
    }

    public var kurzeKante: CGFloat { min(quellgroesse.width, quellgroesse.height) }

    /// Source pixels (y down) to the turned picture's pixels (y down).
    private var drehtransform: CGAffineTransform {
        let breite = quellgroesse.width, hoehe = quellgroesse.height
        switch drehung {
        case .null: return .identity
        case .links90: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: breite)
        case .links180: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: breite, ty: hoehe)
        case .links270: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: hoehe, ty: 0)
        }
    }

    /// Source pixels (y down) to target units (y down).
    public var transform: CGAffineTransform {
        let gedreht = gedrehteGroesse
        let faktor = massstab
        return drehtransform
            .concatenating(CGAffineTransform(translationX: -zuschnitt.minX * gedreht.width,
                                             y: -zuschnitt.minY * gedreht.height))
            .concatenating(CGAffineTransform(scaleX: faktor, y: faktor))
    }

    public func ziel(_ normiert: CGPoint) -> CGPoint {
        CGPoint(x: normiert.x * quellgroesse.width, y: normiert.y * quellgroesse.height).applying(transform)
    }

    public func normiert(_ ziel: CGPoint) -> CGPoint {
        let quelle = ziel.applying(transform.inverted())
        guard quellgroesse.width > 0, quellgroesse.height > 0 else { return .zero }
        return CGPoint(x: quelle.x / quellgroesse.width, y: quelle.y / quellgroesse.height)
    }

    /// A movement in target units as a normalised movement in the original.
    public func normiert(versatz: CGSize) -> CGSize {
        let null = normiert(.zero)
        let ende = normiert(CGPoint(x: versatz.width, y: versatz.height))
        return CGSize(width: ende.x - null.x, height: ende.y - null.y)
    }
}

/// One smoothing for the live stroke and the export: points closer than the threshold are dropped, the rest joined by
/// quadratic curves through their midpoints.
public enum StrichPfad {
    public static func pfad(_ punkte: [CGPoint], mindestabstand: CGFloat = 1.5) -> CGPath {
        let pfad = CGMutablePath()
        var gefiltert: [CGPoint] = []
        for punkt in punkte {
            if let letzter = gefiltert.last, hypot(punkt.x - letzter.x, punkt.y - letzter.y) < mindestabstand { continue }
            gefiltert.append(punkt)
        }
        guard let start = gefiltert.first else { return pfad }
        pfad.move(to: start)
        guard gefiltert.count > 1 else {
            // A tap: a zero-length line with round caps is a dot.
            pfad.addLine(to: start)
            return pfad
        }
        guard gefiltert.count > 2 else {
            pfad.addLine(to: gefiltert[1])
            return pfad
        }
        for index in 1..<(gefiltert.count - 1) {
            let aktuell = gefiltert[index], naechster = gefiltert[index + 1]
            pfad.addQuadCurve(to: CGPoint(x: (aktuell.x + naechster.x) / 2, y: (aktuell.y + naechster.y) / 2),
                              control: aktuell)
        }
        pfad.addLine(to: gefiltert[gefiltert.count - 1])
        return pfad
    }
}
