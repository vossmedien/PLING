import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Takes the place a picture was taken (the EXIF GPS block and its XMP twin) out of a file before it is uploaded.
/// Orientation, colour profile, capture time and camera stay. There is no switch: every picture that leaves Pling
/// goes through here (#44).
///
/// Two ways, both without a visible change:
///  - `CGImageDestinationCopyImageSource` copies the compressed picture as it is and only rewrites the metadata. JPEG
///    and HEIC take this way; an HDR gain map and the pixels stay bit for bit.
///  - PNG and TIFF keep parts of the GPS block on that way (measured on macOS 27.0.1). They are decoded and written
///    again; both writers are lossless, so the pixels stay the same.
/// Every other format that carries a GPS block (AVIF, WebP, RAW) has no lossless way in ImageIO and is refused: a
/// lossy rewrite would change the picture quietly, and the original must never go out with its place.
///
/// The result is read back before it replaces the file: no GPS block left, and the same pictures, sizes, orientation,
/// depth and profile as before. Apple's flag does not reach a manufacturer's MakerNote or custom XMP fields
/// (`kCGImageMetadataShouldExcludeGPS`); only the standard GPS tags are meant here.
public enum Standortbereinigung {
    public enum Ergebnis: Equatable, Sendable {
        /// No picture ImageIO reads, or a picture without a GPS block: the file was not touched, not one byte.
        case unveraendert
        /// The GPS block is gone and the file was replaced in place.
        case bereinigt(Weg)
        /// The GPS block is still there and the file is as it was. It must not be sent.
        case gescheitert
    }

    public enum Weg: Equatable, Sendable {
        /// The compressed picture data was copied unchanged.
        case verlustfrei
        /// PNG and TIFF: decoded and written again with a lossless codec.
        case neuGeschrieben
    }

    /// What the user reads when the place could not be removed; the file is then not sent.
    public static func meldung(dateiname: String) -> String {
        "Der Aufnahmeort ließ sich aus „\(dateiname)“ nicht entfernen. Das Bild wurde nicht gesendet."
    }

    /// Whether any picture in the file carries a GPS block. False for a file ImageIO does not read as a picture.
    public static func hatStandort(_ url: URL) -> Bool {
        guard let quelle = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return hatStandort(quelle)
    }

    /// Removes the GPS block from the file at `url` in place. Blocking file work: call it off the main actor.
    public static func bereinige(_ url: URL) -> Ergebnis {
        guard let quelle = CGImageSourceCreateWithURL(url as CFURL, nil), let typ = CGImageSourceGetType(quelle),
              CGImageSourceGetCount(quelle) > 0, hatStandort(quelle) else { return .unveraendert }
        let vorher = merkmale(quelle)
        // Beside the file, so the swap stays on one volume and is atomic. A folder of its own, because ImageIO leaves
        // a temporary file of its own name behind when a write fails; the folder takes everything with it.
        let ablage = url.deletingLastPathComponent()
            .appendingPathComponent(".standort-\(UUID().uuidString)", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: ablage, withIntermediateDirectories: false)) != nil
        else { return .gescheitert }
        defer { try? FileManager.default.removeItem(at: ablage) }
        let neu = ablage.appendingPathComponent(url.lastPathComponent)
        var wege: [(Weg, (CGImageSource, CFString, URL) -> Bool)] = [(.verlustfrei, kopiereVerlustfrei)]
        if let art = UTType(typ as String), art.conforms(to: .png) || art.conforms(to: .tiff) {
            wege.append((.neuGeschrieben, schreibeNeu))
        }
        for (weg, schreibe) in wege {
            try? FileManager.default.removeItem(at: neu)
            guard schreibe(quelle, typ, neu), istSauber(neu, typ: typ, wie: vorher) else { continue }
            guard (try? FileManager.default.replaceItemAt(url, withItemAt: neu)) != nil else { return .gescheitert }
            return .bereinigt(weg)
        }
        return .gescheitert
    }

    // MARK: - Reading

    private static func hatStandort(_ quelle: CGImageSource) -> Bool {
        for index in 0..<CGImageSourceGetCount(quelle) {
            let eigenschaften = CGImageSourceCopyPropertiesAtIndex(quelle, index, nil) as? [CFString: Any]
            if eigenschaften?[kCGImagePropertyGPSDictionary] != nil { return true }
            if let metadaten = CGImageSourceCopyMetadataAtIndex(quelle, index, nil),
               !standortPfade(metadaten).isEmpty { return true }
        }
        return false
    }

    /// The paths of all GPS tags, EXIF and XMP alike: ImageIO names them `exif:GPS…`.
    private static func standortPfade(_ metadaten: CGImageMetadata) -> [String] {
        var pfade: [String] = []
        let optionen = [kCGImageMetadataEnumerateRecursively: true] as CFDictionary
        CGImageMetadataEnumerateTagsUsingBlock(metadaten, nil, optionen) { pfad, tag in
            let name = (CGImageMetadataTagCopyName(tag) as String?) ?? ""
            if name.lowercased().hasPrefix("gps") { pfade.append(pfad as String) }
            return true
        }
        return pfade
    }

    /// What must be the same after the rewrite, per picture in the file.
    private struct Merkmal {
        let breite: Int?, hoehe: Int?, ausrichtung: Int?, tiefe: Int?, profil: String?, farbmodell: String?
        let alpha: Bool?

        /// A picture without a profile comes back from the rewrite tagged with the profile ImageIO already assumed
        /// when it decoded it (sRGB, Gray Gamma 2.2): the same colours. A named profile has to stay as it is.
        func passt(zu vorher: Merkmal) -> Bool {
            breite == vorher.breite && hoehe == vorher.hoehe && ausrichtung == vorher.ausrichtung
                && tiefe == vorher.tiefe && farbmodell == vorher.farbmodell && alpha == vorher.alpha
                && (vorher.profil == nil || profil == vorher.profil)
        }
    }

    private static func merkmale(_ quelle: CGImageSource) -> [Merkmal] {
        (0..<CGImageSourceGetCount(quelle)).map { index in
            let werte = (CGImageSourceCopyPropertiesAtIndex(quelle, index, nil) as? [CFString: Any]) ?? [:]
            return Merkmal(breite: werte[kCGImagePropertyPixelWidth] as? Int,
                           hoehe: werte[kCGImagePropertyPixelHeight] as? Int,
                           ausrichtung: werte[kCGImagePropertyOrientation] as? Int,
                           tiefe: werte[kCGImagePropertyDepth] as? Int,
                           profil: werte[kCGImagePropertyProfileName] as? String,
                           farbmodell: werte[kCGImagePropertyColorModel] as? String,
                           alpha: werte[kCGImagePropertyHasAlpha] as? Bool)
        }
    }

    private static func istSauber(_ url: URL, typ: CFString, wie vorher: [Merkmal]) -> Bool {
        guard let quelle = CGImageSourceCreateWithURL(url as CFURL, nil),
              let neuerTyp = CGImageSourceGetType(quelle), neuerTyp == typ else { return false }
        let nachher = merkmale(quelle)
        return !hatStandort(quelle) && nachher.count == vorher.count
            && zip(nachher, vorher).allSatisfy { $0.passt(zu: $1) }
    }

    // MARK: - Writing

    /// The metadata is replaced by a copy without the GPS tags; the picture data itself is not decoded.
    private static func kopiereVerlustfrei(_ quelle: CGImageSource, _ typ: CFString, nach ziel: URL) -> Bool {
        guard let alt = CGImageSourceCopyMetadataAtIndex(quelle, 0, nil),
              let metadaten = CGImageMetadataCreateMutableCopy(alt),
              let senke = CGImageDestinationCreateWithURL(ziel as CFURL, typ, CGImageSourceGetCount(quelle), nil)
        else { return false }
        for pfad in standortPfade(metadaten) { CGImageMetadataRemoveTagWithPath(metadaten, nil, pfad as CFString) }
        let optionen: [CFString: Any] = [kCGImageDestinationMetadata: metadaten,
                                         kCGImageMetadataShouldExcludeGPS: true]
        return CGImageDestinationCopyImageSource(senke, quelle, optionen as CFDictionary, nil)
    }

    /// PNG and TIFF only. Every picture is added again from the source with its own properties, minus the GPS block.
    private static func schreibeNeu(_ quelle: CGImageSource, _ typ: CFString, nach ziel: URL) -> Bool {
        let anzahl = CGImageSourceGetCount(quelle)
        guard let senke = CGImageDestinationCreateWithURL(ziel as CFURL, typ, anzahl, nil) else { return false }
        // Loop count of an animated PNG and the like.
        if let datei = CGImageSourceCopyProperties(quelle, nil) { CGImageDestinationSetProperties(senke, datei) }
        for index in 0..<anzahl {
            var optionen: [CFString: Any] = [kCGImagePropertyGPSDictionary: kCFNull as Any,
                                             kCGImageMetadataShouldExcludeGPS: true]
            let werte = CGImageSourceCopyPropertiesAtIndex(quelle, index, nil) as? [CFString: Any]
            if var tiff = werte?[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
               let kompression = tiff[kCGImagePropertyTIFFCompression] as? Int,
               !verlustfreieTIFFKompression.contains(kompression) {
                // A TIFF with JPEG inside must not be compressed lossy a second time: LZW keeps the decoded pixels.
                tiff[kCGImagePropertyTIFFCompression] = 5
                optionen[kCGImagePropertyTIFFDictionary] = tiff
            }
            CGImageDestinationAddImageFromSource(senke, quelle, index, optionen as CFDictionary)
        }
        return CGImageDestinationFinalize(senke)
    }

    /// TIFF compression tags that keep every pixel: none, LZW, PackBits.
    private static let verlustfreieTIFFKompression: Set<Int> = [1, 5, 32773]
}
