import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Invented pictures with an invented place for the tests and the lab of #44: noise in Display P3, turned (orientation
/// 6), with a capture time, a camera and the GPS tags an iPhone writes. Never a real photo, never a real coordinate.
/// The reading side is independent of the product's own check: it asks ImageIO itself and looks at the raw bytes.
public enum Standortbild {
    public static let ausrichtung = 6
    public static let aufnahmezeit = "2001:02:03 04:05:06"
    public static let kamera = "Testkamera 1"
    public static let profil = "Display P3"
    /// Stands in the GPS block as plain ASCII (`GPSMapDatum`), so the raw bytes show whether the block is still there.
    public static let kartendatum = "WGS-84"

    public static var standort: [CFString: Any] {
        [kCGImagePropertyGPSLatitude: 12.3456, kCGImagePropertyGPSLatitudeRef: "N",
         kCGImagePropertyGPSLongitude: 65.4321, kCGImagePropertyGPSLongitudeRef: "E",
         kCGImagePropertyGPSAltitude: 123.0, kCGImagePropertyGPSAltitudeRef: 0,
         kCGImagePropertyGPSDateStamp: "2001:02:03", kCGImagePropertyGPSTimeStamp: "04:05:06",
         kCGImagePropertyGPSImgDirection: 45.0, kCGImagePropertyGPSImgDirectionRef: "T",
         kCGImagePropertyGPSDestBearing: 45.0, kCGImagePropertyGPSDestBearingRef: "T",
         kCGImagePropertyGPSSpeed: 1.5, kCGImagePropertyGPSSpeedRef: "K",
         kCGImagePropertyGPSHPositioningError: 5.0, kCGImagePropertyGPSMapDatum: kartendatum]
    }

    public struct Form: Sendable {
        public var bits = 8
        public var alpha = false
        public var grau = false
        public var saat: UInt32 = 44
        public init(bits: Int = 8, alpha: Bool = false, grau: Bool = false, saat: UInt32 = 44) {
            self.bits = bits
            self.alpha = alpha
            self.grau = grau
            self.saat = saat
        }
    }

    public struct Fehler: Error, CustomStringConvertible {
        public let description: String
    }

    /// Noise, so a lossy rewrite would show in the pixels at once.
    public static func bild(breite: Int = 96, hoehe: Int = 64, form: Form = Form()) -> CGImage {
        let kanaele = form.grau ? 1 : 4
        let zeile = breite * kanaele * form.bits / 8
        var info = form.grau ? CGImageAlphaInfo.none.rawValue
            : (form.alpha ? CGImageAlphaInfo.last.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)
        if form.bits == 16 { info |= CGBitmapInfo.byteOrder16Little.rawValue }
        var daten = Data(count: zeile * hoehe)
        var zufall = form.saat
        daten.withUnsafeMutableBytes { bytes in
            for index in 0..<(zeile * hoehe) {
                zufall = zufall &* 1_664_525 &+ 1_013_904_223
                bytes[index] = UInt8(zufall >> 24)
            }
        }
        let raum = form.grau ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.displayP3)!
        return CGImage(width: breite, height: hoehe, bitsPerComponent: form.bits, bitsPerPixel: form.bits * kanaele,
                       bytesPerRow: zeile, space: raum, bitmapInfo: CGBitmapInfo(rawValue: info),
                       provider: CGDataProvider(data: daten as CFData)!, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)!
    }

    public static func eigenschaften(mitStandort: Bool) -> [CFString: Any] {
        var werte: [CFString: Any] = [
            kCGImagePropertyOrientation: ausrichtung,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: aufnahmezeit] as [CFString: Any],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Erfunden",
                                             kCGImagePropertyTIFFModel: kamera] as [CFString: Any],
        ]
        if mitStandort { werte[kCGImagePropertyGPSDictionary] = standort }
        return werte
    }

    /// Writes one file with these pictures. `zusatz` adds an invented HDR gain map to the first picture.
    public static func schreibe(_ typ: UTType, nach url: URL, mitStandort: Bool = true, bilder: [CGImage]? = nil,
                                zusatz: Bool = false) throws {
        let bilder = bilder ?? [bild()]
        guard let senke = CGImageDestinationCreateWithURL(url as CFURL, typ.identifier as CFString, bilder.count, nil)
        else { throw Fehler(description: "ImageIO schreibt \(typ.identifier) nicht") }
        for (index, bild) in bilder.enumerated() {
            CGImageDestinationAddImage(senke, bild, eigenschaften(mitStandort: mitStandort) as CFDictionary)
            if zusatz, index == 0 {
                let beschreibung: [CFString: Any] = [kCGImagePropertyWidth: 48, kCGImagePropertyHeight: 32,
                                                     kCGImagePropertyBytesPerRow: 48,
                                                     kCGImagePropertyPixelFormat: 0x4C30_3038] // 'L008'
                let karte: [CFString: Any] = [kCGImageAuxiliaryDataInfoData: Data((0..<(48 * 32)).map { UInt8($0 % 251) }),
                                              kCGImageAuxiliaryDataInfoDataDescription: beschreibung]
                CGImageDestinationAddAuxiliaryDataInfo(senke, kCGImageAuxiliaryDataTypeHDRGainMap, karte as CFDictionary)
            }
        }
        guard CGImageDestinationFinalize(senke) else { throw Fehler(description: "\(url.lastPathComponent) nicht geschrieben") }
    }

    // MARK: - Reading, independent of the product

    public struct Befund: Equatable, Sendable, CustomStringConvertible {
        /// Keys of the GPS dictionary and paths of GPS tags in EXIF and XMP, over all pictures of the file.
        public var standort: [String] = []
        /// The GPS block's ASCII datum stands in the raw bytes.
        public var datumInBytes = false
        public var anzahl = 0
        public var ausrichtung: Int?
        public var aufnahmezeit: String?
        public var kamera: String?
        public var profil: String?
        public var breite: Int?
        public var hoehe: Int?
        public var verstaerkungskarte = false

        public var description: String {
            "Standort \(standort.isEmpty ? "keiner" : "\(standort.count) Felder"), Datum in Bytes \(datumInBytes), "
                + "\(anzahl) Bild(er), Ausrichtung \(ausrichtung.map(String.init) ?? "-"), Zeit \(aufnahmezeit ?? "-"), "
                + "Kamera \(kamera ?? "-"), Profil \(profil ?? "-"), \(breite ?? 0)×\(hoehe ?? 0)"
        }
    }

    public static func befund(_ daten: Data) -> Befund {
        var befund = Befund()
        befund.datumInBytes = daten.range(of: Data(kartendatum.utf8)) != nil
        guard let quelle = CGImageSourceCreateWithData(daten as CFData, nil) else { return befund }
        befund.anzahl = CGImageSourceGetCount(quelle)
        for index in 0..<befund.anzahl {
            let werte = (CGImageSourceCopyPropertiesAtIndex(quelle, index, nil) as? [CFString: Any]) ?? [:]
            if let gps = werte[kCGImagePropertyGPSDictionary] as? [CFString: Any] {
                befund.standort += gps.keys.map { "\(index):\($0)" }
            }
            if let metadaten = CGImageSourceCopyMetadataAtIndex(quelle, index, nil) {
                let optionen = [kCGImageMetadataEnumerateRecursively: true] as CFDictionary
                CGImageMetadataEnumerateTagsUsingBlock(metadaten, nil, optionen) { pfad, _ in
                    if (pfad as String).lowercased().contains("gps") { befund.standort.append("\(index):\(pfad)") }
                    return true
                }
            }
            guard index == 0 else { continue }
            befund.ausrichtung = werte[kCGImagePropertyOrientation] as? Int
            befund.aufnahmezeit = (werte[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String
            befund.kamera = (werte[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String
            befund.profil = werte[kCGImagePropertyProfileName] as? String
            befund.breite = werte[kCGImagePropertyPixelWidth] as? Int
            befund.hoehe = werte[kCGImagePropertyPixelHeight] as? Int
            befund.verstaerkungskarte =
                CGImageSourceCopyAuxiliaryDataInfoAtIndex(quelle, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil
        }
        befund.standort.sort()
        return befund
    }

    public static func befund(_ url: URL) -> Befund {
        befund((try? Data(contentsOf: url)) ?? Data())
    }

    /// The decoded samples of one picture as ImageIO hands them out, with their layout: equal before and after means
    /// not one pixel changed (no rendering in between that could hide a difference).
    public static func rohpixel(_ daten: Data, bild index: Int = 0) -> Data? {
        guard let quelle = CGImageSourceCreateWithData(daten as CFData, nil),
              let bild = CGImageSourceCreateImageAtIndex(quelle, index, nil),
              let proben = bild.dataProvider?.data as Data? else { return nil }
        let kopf = "\(bild.width)x\(bild.height) \(bild.bitsPerComponent)/\(bild.bitsPerPixel) \(bild.bytesPerRow) "
            + "\(bild.bitmapInfo.rawValue) \(bild.colorSpace?.name as String? ?? "-")|"
        return Data(kopf.utf8) + proben
    }

    public static func rohpixel(_ url: URL, bild index: Int = 0) -> Data? {
        (try? Data(contentsOf: url)).flatMap { rohpixel($0, bild: index) }
    }

    /// The entropy-coded part of a JPEG, from the start-of-scan marker to the end: identical bytes mean the picture
    /// was not compressed again. Nil when the file is not a JPEG with a scan.
    public static func jpegScan(_ daten: Data) -> Data? {
        let bytes = [UInt8](daten)
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
        var stelle = 2
        while stelle + 4 <= bytes.count, bytes[stelle] == 0xFF {
            if bytes[stelle + 1] == 0xDA { return Data(bytes[stelle...]) }
            stelle += 2 + (Int(bytes[stelle + 2]) << 8 | Int(bytes[stelle + 3]))
        }
        return nil
    }
}
