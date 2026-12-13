import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A still from a video file, for stories whose event carries no thumbnail. Runs only when a view asks for it; the
/// chat rows keep their placeholder so scrolling never downloads a whole film.
public enum VideoBild {
    /// A story preview never loads a full film: 25 MB is the ceiling for the on-demand still.
    public static let maxVorschauBytes: Int64 = 25 * 1024 * 1024

    /// Whether a declared media size may be fetched just for a list/story still. An unknown size is allowed and the
    /// download path still enforces the same limit after it knows the real size.
    public static func standbildErlaubt(mediaSize: Int64?) -> Bool {
        (mediaSize ?? 0) <= maxVorschauBytes
    }

    /// Runs a still extraction and removes the decrypted file afterwards, also when the body returns nil or throws.
    public static func entferneNachGebrauch<T: Sendable>(_ datei: URL, _ body: @Sendable () async throws -> T) async rethrows -> T {
        defer { try? FileManager.default.removeItem(at: datei) }
        return try await body()
    }

    /// The MIME of a generated still. JPEG keeps a 640 px preview small enough for every bridge.
    public static let vorschauMimetype = "image/jpeg"

    /// A frame near the start, at most 640 px, JPEG encoded. The same still serves the sender's thumbnail and the
    /// row preview of a received video.
    public static func vorschau(_ url: URL, sekunde: Double = 0.1) async -> Data? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        let zeit = CMTime(seconds: sekunde, preferredTimescale: 600)
        guard let bild = try? await generator.image(at: zeit).image else { return nil }
        let daten = NSMutableData()
        guard let ziel = CGImageDestinationCreateWithData(daten, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(ziel, bild, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(ziel) else { return nil }
        return daten as Data
    }
}
