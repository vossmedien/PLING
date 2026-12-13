import Foundation

/// Why a chosen GIF could not become a file for the existing attachment sender.
public enum GifSendError: Error, Equatable, Sendable {
    case noGifRendition
    case tooLarge(Int)
    case notAnimatedImage
    case downloadFailed

    public var message: String { message(fuer: .gif) }

    public func message(fuer art: GifArt) -> String {
        guard art == .sticker else { return gifText }
        switch self {
        case .noGifRendition: return "Für diesen Sticker gibt es keine passende Fassung."
        case .tooLarge: return "Dieser Sticker ist zu groß für den Versand."
        case .notAnimatedImage: return "GIPHY hat kein Bild geliefert."
        case .downloadFailed: return "Der Sticker konnte nicht geladen werden."
        }
    }

    private var gifText: String {
        switch self {
        case .noGifRendition:
            return "Für dieses GIF gibt es keine passende animierte Fassung."
        case .tooLarge:
            return "Dieses GIF ist zu groß für den Versand."
        case .notAnimatedImage:
            return "GIPHY hat kein animiertes Bild geliefert."
        case .downloadFailed:
            return "Das GIF konnte nicht geladen werden."
        }
    }
}

/// Picks the rendition that is small enough for every connected bridge.
///
/// Matrix uploads happen first for bridges; the smallest verified consumer limit in the chain is WhatsApp's
/// 16 MB. 2 MB stays far below it and below the 50 MB homeserver/Telegram cap, while still looking good in a chat.
public enum GifPreviewChoice {
    /// Smallest first: a tile is at most 120 pt wide, and every visible tile animates while the picker is open.
    /// `fixed_width`/`fixed_height` are the fallback for responses that carry no small rendition.
    public static let order: [GifRendition.Kind] = [
        .fixedWidthSmall, .fixedHeightSmall, .previewGif, .fixedWidth, .fixedHeight, .downsized, .original,
    ]

    /// The animated file a tile may play. `previewURL` is the same value the API parser stores.
    public static func url(for item: GifItem) -> URL? {
        if let stored = item.previewURL { return stored }
        let byKind = Dictionary(item.renditions.map { ($0.kind, $0) }, uniquingKeysWith: { first, _ in first })
        return order.compactMap { byKind[$0]?.url }.first
    }
}

public enum GifRenditionChoice {
    public static let maxSendBytes = 2_000_000

    /// Preferred order for a chat: 200 px high, then the downscaled variants, then the larger originals.
    static let order: [GifRendition.Kind] = [
        .fixedHeight, .downsized, .fixedWidth, .original, .fixedHeightSmall, .fixedWidthSmall, .downsizedMedium,
    ]

    public static func choose(from item: GifItem, maxBytes: Int = maxSendBytes) -> GifRendition? {
        let byKind = Dictionary(item.renditions.map { ($0.kind, $0) }, uniquingKeysWith: { first, _ in first })
        // A known size at or below the cap wins.
        for kind in order {
            if let rendition = byKind[kind], let size = rendition.byteCount, size <= maxBytes { return rendition }
        }
        // GIPHY omitted the size: the downloader still enforces the same cap byte by byte.
        for kind in order where byKind[kind]?.byteCount == nil {
            if let rendition = byKind[kind] { return rendition }
        }
        return nil
    }
}
