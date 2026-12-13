import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Reads a picture for the editor and writes the result. The written file carries pixels and a colour profile, never
/// the source's metadata: no EXIF, no GPS, no camera model, no date.
public enum BildExport {
    public static let qualitaet = 0.9

    /// Still pictures only: an animated picture (GIF, APNG, animated WebP/HEIC) has more than one frame.
    public static func istBearbeitbar(_ url: URL) -> Bool {
        guard let typ = UTType(filenameExtension: url.pathExtension), typ.conforms(to: .image),
              !typ.conforms(to: .gif), !typ.conforms(to: .svg), !typ.conforms(to: .pdf) else { return false }
        guard let quelle = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(quelle) == 1
    }

    /// The picture upright and at working size. Orientation is baked into the pixels. Call off the main thread.
    public static func laden(_ url: URL, maxKante: Int = BildRender.maxKante) -> CGImage? {
        guard let quelle = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return laden(quelle, maxKante: maxKante)
    }

    public static func laden(_ daten: Data, maxKante: Int = BildRender.maxKante) -> CGImage? {
        guard let quelle = CGImageSourceCreateWithData(daten as CFData, nil) else { return nil }
        return laden(quelle, maxKante: maxKante)
    }

    private static func laden(_ quelle: CGImageSource, maxKante: Int) -> CGImage? {
        guard maxKante > 0, CGImageSourceGetCount(quelle) > 0 else { return nil }
        let optionen: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxKante,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(quelle, 0, optionen as CFDictionary)
    }

    /// JPEG at 0.9, PNG only when the picture has transparency. Nothing of the source's properties is copied.
    public static func daten(_ bild: CGImage, alpha: Bool) -> (daten: Data, typ: UTType)? {
        let typ: UTType = alpha ? .png : .jpeg
        let aus = NSMutableData()
        guard let ziel = CGImageDestinationCreateWithData(aus, typ.identifier as CFString, 1, nil) else { return nil }
        var eigenschaften: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        if !alpha { eigenschaften[kCGImageDestinationLossyCompressionQuality] = qualitaet }
        CGImageDestinationAddImage(ziel, bild, eigenschaften as CFDictionary)
        guard CGImageDestinationFinalize(ziel) else { return nil }
        return (aus as Data, typ)
    }

    /// „<Originalname ohne Endung> bearbeitet.jpg“; without a usable name „Bild bearbeitet.jpg“.
    public static func dateiname(original: String?, alpha: Bool) -> String {
        let endung = alpha ? "png" : "jpg"
        let zusatz = " bearbeitet"
        var stamm = "Bild"
        if let original, !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let sicher = MedienName.sicher(original)
            let ohneEndung = (sicher as NSString).deletingPathExtension
            if !ohneEndung.isEmpty, sicher != "anhang" { stamm = ohneEndung }
        }
        // A second edit of the same draft does not stack the suffix.
        if stamm.hasSuffix(zusatz) { stamm.removeLast(zusatz.count) }
        if stamm.isEmpty { stamm = "Bild" }
        let grenze = MedienName.grenze - zusatz.count - endung.count - 1
        return String(stamm.prefix(max(1, grenze))) + zusatz + "." + endung
    }

    public static let ordnerpraefix = "pling-source-messingno-bildeditor-"

    /// Writes the result into an own temporary folder, so the file keeps its readable name. The caller removes the
    /// folder with `entfernen` once the picture is sent or discarded.
    public static func schreiben(_ bild: CGImage, original: String?) throws -> URL {
        let alpha = BildRender.istDurchsichtig(bild)
        guard let ergebnis = daten(bild, alpha: alpha) else { throw CocoaError(.fileWriteUnknown) }
        let ordner = FileManager.default.temporaryDirectory
            .appendingPathComponent(ordnerpraefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        let ziel = ordner.appendingPathComponent(dateiname(original: original, alpha: alpha))
        do {
            // Decrypted content: protected like the viewer's share copy.
            try ergebnis.daten.write(to: ziel, options: [.atomic, .completeFileProtection])
        } catch {
            try? FileManager.default.removeItem(at: ordner)
            throw error
        }
        return ziel
    }

    /// Removes a file written by `schreiben` together with its folder. Other files are left alone.
    public static func entfernen(_ url: URL) {
        let ordner = url.deletingLastPathComponent()
        guard ordner.lastPathComponent.hasPrefix(ordnerpraefix) else { return }
        try? FileManager.default.removeItem(at: ordner)
    }
}
