import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

/// Whether received bytes really are a picture. The viewer asks this before it builds a platform image,
/// so a corrupt file becomes a visible error with a retry instead of an endless spinner. ImageIO reads the
/// container on Mac and iPhone alike; the check is unit-tested with an invented valid and an invalid PNG.
public enum MedienBildpruefung {
    public static func dekodierbar(_ daten: Data) -> Bool {
        #if canImport(ImageIO)
        guard !daten.isEmpty,
              let quelle = CGImageSourceCreateWithData(daten as CFData, nil),
              CGImageSourceGetCount(quelle) > 0 else { return false }
        return CGImageSourceCreateImageAtIndex(quelle, 0, nil) != nil
        #else
        return false
        #endif
    }
}
