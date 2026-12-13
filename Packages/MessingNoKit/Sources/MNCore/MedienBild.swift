import Foundation
#if canImport(ImageIO)
import ImageIO
import UniformTypeIdentifiers

/// Pictures are decoded at display size, not in their full resolution. ImageIO reads only what the thumbnail
/// needs, so a 100-megapixel photo does not become a 400 MB bitmap on the main actor. The full resolution is
/// decoded again only when the viewer zooms in.
public enum MedienBild {
    public static func verkleinert(_ daten: Data, maxPixel: Int) -> Data? {
        guard maxPixel > 0, let quelle = CGImageSourceCreateWithData(daten as CFData, nil) else { return nil }
        let optionen: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let bild = CGImageSourceCreateThumbnailAtIndex(quelle, 0, optionen as CFDictionary) else { return nil }
        let aus = NSMutableData()
        guard let ziel = CGImageDestinationCreateWithData(aus, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(ziel, bild, nil)
        return CGImageDestinationFinalize(ziel) ? (aus as Data) : nil
    }

    /// A decoded picture at display size, produced with `kCGImageSourceShouldCacheImmediately`: the bitmap is
    /// ready before it reaches the main actor. Call this off the main thread.
    public static func cgBild(_ daten: Data, maxPixel: Int) -> CGImage? {
        guard maxPixel > 0, let quelle = CGImageSourceCreateWithData(daten as CFData, nil) else { return nil }
        let optionen: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(quelle, 0, optionen as CFDictionary)
    }

    /// Width and height in pixels, without decoding the picture.
    public static func pixelgroesse(_ daten: Data) -> (breite: Int, hoehe: Int)? {
        guard let quelle = CGImageSourceCreateWithData(daten as CFData, nil),
              let eigenschaften = CGImageSourceCopyPropertiesAtIndex(quelle, 0, nil) as? [CFString: Any],
              let breite = eigenschaften[kCGImagePropertyPixelWidth] as? Int,
              let hoehe = eigenschaften[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (breite, hoehe)
    }
}
#endif
