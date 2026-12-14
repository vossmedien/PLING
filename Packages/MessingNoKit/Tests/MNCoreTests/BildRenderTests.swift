import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import MNCore

/// Invented pictures only: coloured halves drawn in the test, with invented GPS coordinates where metadata matters.
enum Testbild {
    /// Left half red, right half blue.
    static func zweifarbig(breite: Int, hoehe: Int, alpha: Bool = false) -> CGImage {
        let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        let kontext = CGContext(data: nil, width: breite, height: hoehe, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)!
        kontext.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        kontext.fill(CGRect(x: 0, y: 0, width: breite / 2, height: hoehe))
        kontext.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        kontext.fill(CGRect(x: breite / 2, y: 0, width: breite - breite / 2, height: hoehe))
        return kontext.makeImage()!
    }

    /// RGBA of one pixel, `y` counted from the top.
    static func pixel(_ bild: CGImage, x: Int, y: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        bytes.withUnsafeMutableBytes { puffer in
            let kontext = CGContext(data: puffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            kontext.draw(bild, in: CGRect(x: -x, y: -(bild.height - 1 - y), width: bild.width, height: bild.height))
        }
        return bytes
    }

    static func istRot(_ p: [UInt8]) -> Bool { p[0] > 200 && p[1] < 70 && p[2] < 70 }
    static func istBlau(_ p: [UInt8]) -> Bool { p[0] < 70 && p[1] < 70 && p[2] > 200 }
    static func istGruen(_ p: [UInt8]) -> Bool { p[0] < 120 && p[1] > 150 && p[2] < 150 }

    static func eigenschaften(_ daten: Data) -> [CFString: Any] {
        let quelle = CGImageSourceCreateWithData(daten as CFData, nil)!
        return CGImageSourceCopyPropertiesAtIndex(quelle, 0, nil) as? [CFString: Any] ?? [:]
    }
}

@Suite struct BildRenderTests {
    @Test func outputSizeFollowsCropTurnAndLimit() {
        let quelle = CGSize(width: 4000, height: 3000)
        let quadrat = BildBearbeitung(zuschnitt: BildBearbeitung.zuschnitt(seitenverhaeltnis: 1, in: quelle))
        #expect(BildRender.ausgabegroesse(quellgroesse: quelle, bearbeitung: quadrat) == (3000, 3000))
        #expect(BildRender.ausgabegroesse(quellgroesse: quelle, bearbeitung: BildBearbeitung(drehung: .links90))
            == (3000, 4000))
        let gross = BildRender.ausgabegroesse(quellgroesse: CGSize(width: 9000, height: 6000),
                                              bearbeitung: BildBearbeitung())
        #expect(gross == (4096, 2731))
        // Never scaled up.
        #expect(BildRender.ausgabegroesse(quellgroesse: CGSize(width: 300, height: 200), bearbeitung: BildBearbeitung())
            == (300, 200))
    }

    @Test func unchangedRenderKeepsThePicture() throws {
        let quelle = Testbild.zweifarbig(breite: 40, hoehe: 20)
        let bild = try #require(BildRender.rendern(quelle: quelle, bearbeitung: BildBearbeitung()))
        #expect(bild.width == 40 && bild.height == 20)
        #expect(Testbild.istRot(Testbild.pixel(bild, x: 5, y: 10)))
        #expect(Testbild.istBlau(Testbild.pixel(bild, x: 35, y: 10)))
    }

    @Test func turningLeftPutsTheRightHalfOnTop() throws {
        let quelle = Testbild.zweifarbig(breite: 40, hoehe: 20)
        let bild = try #require(BildRender.rendern(quelle: quelle, bearbeitung: BildBearbeitung(drehung: .links90)))
        #expect(bild.width == 20 && bild.height == 40)
        #expect(Testbild.istBlau(Testbild.pixel(bild, x: 10, y: 5)))
        #expect(Testbild.istRot(Testbild.pixel(bild, x: 10, y: 35)))
    }

    @Test func cropKeepsOnlyTheChosenPart() throws {
        let quelle = Testbild.zweifarbig(breite: 40, hoehe: 20)
        let rechts = BildBearbeitung(zuschnitt: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        let bild = try #require(BildRender.rendern(quelle: quelle, bearbeitung: rechts))
        #expect(bild.width == 20 && bild.height == 20)
        #expect(Testbild.istBlau(Testbild.pixel(bild, x: 2, y: 10)))
        #expect(Testbild.istBlau(Testbild.pixel(bild, x: 17, y: 10)))
    }

    @Test func aStrokeIsDrawnWhereItWasPlacedAndNowhereElse() throws {
        let quelle = Testbild.zweifarbig(breite: 200, hoehe: 100)
        let gruen = EditorFarbe.gruen
        let strich = Strich(farbe: gruen, staerke: 0.1, punkte: [CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.9, y: 0.5)])
        let bild = try #require(BildRender.rendern(quelle: quelle, bearbeitung: BildBearbeitung(ebenen: [.strich(strich)])))
        #expect(Testbild.istGruen(Testbild.pixel(bild, x: 100, y: 50)))
        #expect(Testbild.istRot(Testbild.pixel(bild, x: 5, y: 5)))
        #expect(Testbild.istBlau(Testbild.pixel(bild, x: 195, y: 95)))
        // The base under the live canvas carries no layers.
        let basis = try #require(BildRender.rendern(quelle: quelle, bearbeitung: BildBearbeitung(ebenen: [.strich(strich)]),
                                                    ebenen: false))
        #expect(Testbild.istRot(Testbild.pixel(basis, x: 50, y: 50)))
    }

    @Test func aStrokeStaysOnItsContentAfterTurnAndCrop() throws {
        let quelle = Testbild.zweifarbig(breite: 200, hoehe: 100)
        // A dot in the middle of the blue half.
        let punkt = Strich(farbe: .gruen, staerke: 0.2, punkte: [CGPoint(x: 0.75, y: 0.5)])
        var bearbeitung = BildBearbeitung(ebenen: [.strich(punkt)], zuschnitt: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        bearbeitung.dreheLinks()
        let bild = try #require(BildRender.rendern(quelle: quelle, bearbeitung: bearbeitung))
        #expect(bild.width == 100 && bild.height == 100)
        #expect(Testbild.istGruen(Testbild.pixel(bild, x: 50, y: 50)))
        #expect(Testbild.istBlau(Testbild.pixel(bild, x: 5, y: 5)))
    }

    @Test func aFilledTextCoversItsCentre() throws {
        let quelle = Testbild.zweifarbig(breite: 400, hoehe: 200)
        let text = TextEbene(inhalt: "MMMM", farbe: .gruen, stil: .mitFlaeche, mitte: CGPoint(x: 0.25, y: 0.5),
                             hoehe: 0.15)
        let bild = try #require(BildRender.rendern(quelle: quelle, bearbeitung: BildBearbeitung(ebenen: [.text(text)])))
        let rand = TextMass.groesse(text, quellgroesse: CGSize(width: 400, height: 200))
        // Just inside the label's left edge there is background colour, far away the picture.
        let links = Int(100 - rand.width / 2)
        #expect(links > 10)
        let innen = Testbild.pixel(bild, x: links + 4, y: 100)
        #expect(Testbild.istRot(Testbild.pixel(bild, x: links - 6, y: 100)))
        #expect(Testbild.istGruen(innen))
        #expect(Testbild.istBlau(Testbild.pixel(bild, x: 390, y: 10)))
    }

    @Test func alphaSourcesKeepTheirAlpha() throws {
        let mit = Testbild.zweifarbig(breite: 20, hoehe: 20, alpha: true)
        let ohne = Testbild.zweifarbig(breite: 20, hoehe: 20)
        // #require nested inside #expect does not compile (recursive macro expansion); hoist it.
        let mitBild = try #require(BildRender.rendern(quelle: mit, bearbeitung: BildBearbeitung()))
        let ohneBild = try #require(BildRender.rendern(quelle: ohne, bearbeitung: BildBearbeitung()))
        #expect(BildRender.hatAlpha(mitBild))
        #expect(!BildRender.hatAlpha(ohneBild))
    }
}

@Suite struct BildExportTests {
    /// A JPEG as a camera writes it: sideways pixels with orientation 6 and GPS, EXIF and TIFF blocks.
    private func kamerabild() throws -> Data {
        let aus = NSMutableData()
        let ziel = try #require(CGImageDestinationCreateWithData(aus, UTType.jpeg.identifier as CFString, 1, nil))
        let eigenschaften: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 34.25, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2001:02:03 04:05:06",
                                             kCGImagePropertyExifLensModel: "Erfundene Linse"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Erfunden", kCGImagePropertyTIFFModel: "Kamera 1"],
        ]
        CGImageDestinationAddImage(ziel, Testbild.zweifarbig(breite: 40, hoehe: 20), eigenschaften as CFDictionary)
        #expect(CGImageDestinationFinalize(ziel))
        return aus as Data
    }

    @Test func theFixtureReallyCarriesMetadata() throws {
        let eigenschaften = Testbild.eigenschaften(try kamerabild())
        #expect(eigenschaften[kCGImagePropertyGPSDictionary] != nil)
        #expect((eigenschaften[kCGImagePropertyOrientation] as? Int) == 6)
        let tiff = eigenschaften[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        #expect(tiff?[kCGImagePropertyTIFFMake] as? String == "Erfunden")
    }

    @Test func loadingBakesTheOrientationIntoThePixels() throws {
        let bild = try #require(BildExport.laden(try kamerabild()))
        // Orientation 6 shows the stored picture turned right: 40×20 becomes 20×40, the left (red) half is on top.
        #expect(bild.width == 20 && bild.height == 40)
        #expect(Testbild.istRot(Testbild.pixel(bild, x: 10, y: 5)))
        #expect(Testbild.istBlau(Testbild.pixel(bild, x: 10, y: 35)))
    }

    @Test func theExportCarriesNoMetadata() throws {
        let quelle = try #require(BildExport.laden(try kamerabild()))
        let bild = try #require(BildRender.rendern(quelle: quelle, bearbeitung: BildBearbeitung()))
        let ergebnis = try #require(BildExport.daten(bild, alpha: false))
        #expect(ergebnis.typ == .jpeg)
        let eigenschaften = Testbild.eigenschaften(ergebnis.daten)
        #expect(eigenschaften[kCGImagePropertyGPSDictionary] == nil)
        #expect((eigenschaften[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
        let exif = eigenschaften[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] == nil)
        #expect(exif[kCGImagePropertyExifLensModel] == nil)
        let tiff = eigenschaften[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        #expect(tiff[kCGImagePropertyTIFFMake] == nil && tiff[kCGImagePropertyTIFFModel] == nil)
        #expect(tiff[kCGImagePropertyTIFFDateTime] == nil)
        // The invented coordinates and names appear nowhere in the bytes either.
        for spur in ["Erfunden", "Kamera 1", "Erfundene Linse", "2001:02:03"] {
            #expect(ergebnis.daten.range(of: Data(spur.utf8)) == nil)
        }
        #expect((eigenschaften[kCGImagePropertyPixelWidth] as? Int) == 20)
        #expect((eigenschaften[kCGImagePropertyPixelHeight] as? Int) == 40)
    }

    @Test func transparencyDecidesTheFormat() throws {
        let mit = try #require(BildExport.daten(Testbild.zweifarbig(breite: 10, hoehe: 10, alpha: true), alpha: true))
        #expect(mit.typ == .png)
        #expect(mit.daten.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
        let ohne = try #require(BildExport.daten(Testbild.zweifarbig(breite: 10, hoehe: 10), alpha: false))
        #expect(ohne.typ == .jpeg)
        #expect(ohne.daten.prefix(2) == Data([0xFF, 0xD8]))
    }

    @Test func namesAreCleanAndCarryTheSuffixOnce() {
        #expect(BildExport.dateiname(original: "Urlaub.HEIC", alpha: false) == "Urlaub bearbeitet.jpg")
        #expect(BildExport.dateiname(original: "Logo.png", alpha: true) == "Logo bearbeitet.png")
        #expect(BildExport.dateiname(original: nil, alpha: false) == "Bild bearbeitet.jpg")
        #expect(BildExport.dateiname(original: "  ", alpha: false) == "Bild bearbeitet.jpg")
        #expect(BildExport.dateiname(original: "ohne-endung", alpha: false) == "ohne-endung bearbeitet.jpg")
        #expect(BildExport.dateiname(original: "../../etc/pass:wd.jpg", alpha: false) == "pass_wd bearbeitet.jpg")
        #expect(BildExport.dateiname(original: "Urlaub bearbeitet.jpg", alpha: false) == "Urlaub bearbeitet.jpg")
        let lang = BildExport.dateiname(original: String(repeating: "a", count: 400) + ".jpg", alpha: false)
        #expect(lang.count <= MedienName.grenze && lang.hasSuffix(" bearbeitet.jpg"))
    }

    @Test func stillPicturesOnly() throws {
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("bildexport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let jpeg = ordner.appendingPathComponent("bild.jpg")
        try kamerabild().write(to: jpeg)
        #expect(BildExport.istBearbeitbar(jpeg))
        // Two frames: an animation.
        let gif = ordner.appendingPathComponent("bewegt.gif")
        let ziel = try #require(CGImageDestinationCreateWithURL(gif as CFURL, UTType.gif.identifier as CFString, 2, nil))
        CGImageDestinationAddImage(ziel, Testbild.zweifarbig(breite: 8, hoehe: 8), nil)
        CGImageDestinationAddImage(ziel, Testbild.zweifarbig(breite: 8, hoehe: 8), nil)
        #expect(CGImageDestinationFinalize(ziel))
        #expect(!BildExport.istBearbeitbar(gif))
        let pdf = ordner.appendingPathComponent("bericht.pdf")
        try Data("%PDF-1.4".utf8).write(to: pdf)
        #expect(!BildExport.istBearbeitbar(pdf))
        let kaputt = ordner.appendingPathComponent("kaputt.jpg")
        try Data("kein bild".utf8).write(to: kaputt)
        #expect(BildExport.laden(kaputt) == nil)
    }

    @Test func writingAndRemovingUsesAnOwnFolder() throws {
        let bild = Testbild.zweifarbig(breite: 10, hoehe: 10)
        let url = try BildExport.schreiben(bild, original: "Foto.heic")
        #expect(url.lastPathComponent == "Foto bearbeitet.jpg")
        #expect(url.deletingLastPathComponent().lastPathComponent.hasPrefix(BildExport.ordnerpraefix))
        #expect(FileManager.default.fileExists(atPath: url.path))
        BildExport.entfernen(url)
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        // A foreign file is never removed.
        let fremd = FileManager.default.temporaryDirectory.appendingPathComponent("fremd-\(UUID().uuidString).jpg")
        try Data("x".utf8).write(to: fremd)
        defer { try? FileManager.default.removeItem(at: fremd) }
        BildExport.entfernen(fremd)
        #expect(FileManager.default.fileExists(atPath: fremd.path))
    }

    @Test func aPictureLargerThanTheLimitIsLoadedAtTheLimit() throws {
        let gross = Testbild.zweifarbig(breite: 5000, hoehe: 40)
        let daten = try #require(BildExport.daten(gross, alpha: false)).daten
        let geladen = try #require(BildExport.laden(daten))
        #expect(geladen.width == BildRender.maxKante)
        #expect((32...33).contains(geladen.height))
        let klein = try #require(BildExport.laden(daten, maxKante: 500))
        #expect(max(klein.width, klein.height) == 500)
    }

    @Test func onlyRealTransparencyBecomesAPNG() throws {
        // An alpha channel with every pixel opaque, as many screenshots have it.
        let deckend = try #require(BildRender.rendern(quelle: Testbild.zweifarbig(breite: 12, hoehe: 12, alpha: true),
                                                      bearbeitung: BildBearbeitung()))
        #expect(BildRender.hatAlpha(deckend))
        #expect(!BildRender.istDurchsichtig(deckend))
        let alsJPEG = try BildExport.schreiben(deckend, original: "Bildschirmfoto.png")
        defer { BildExport.entfernen(alsJPEG) }
        #expect(alsJPEG.pathExtension == "jpg")

        let kontext = try #require(CGContext(data: nil, width: 12, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        kontext.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        kontext.fill(CGRect(x: 0, y: 0, width: 6, height: 12))
        let quelle = try #require(kontext.makeImage())
        let loch = try #require(BildRender.rendern(quelle: quelle, bearbeitung: BildBearbeitung()))
        #expect(BildRender.istDurchsichtig(loch))
        let alsPNG = try BildExport.schreiben(loch, original: "Logo.png")
        defer { BildExport.entfernen(alsPNG) }
        #expect(alsPNG.pathExtension == "png")
        #expect(!BildRender.istDurchsichtig(Testbild.zweifarbig(breite: 4, hoehe: 4)))
    }

    @Test func aCropBetweenPixelsLeavesNoUnpaintedEdge() throws {
        // 201 × 400 cropped to half the width: 100.5 source pixels become 101 target pixels.
        let quelle = Testbild.zweifarbig(breite: 201, hoehe: 400)
        var stand = BildBearbeitung()
        stand.zuschnitt = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        let bild = try #require(BildRender.rendern(quelle: quelle, bearbeitung: stand))
        #expect(bild.width == 101)
        let rand = Testbild.pixel(bild, x: bild.width - 1, y: bild.height - 1)
        #expect(rand[2] > 200 && rand[0] < 60)
    }
}
