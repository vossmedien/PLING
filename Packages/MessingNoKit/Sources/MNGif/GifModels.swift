import Foundation

/// What the picker offers. A sticker is a GIPHY item like a GIF (same renditions); only the endpoint family, the
/// list of recently sent ids and the words differ. It goes out as a picture, as `docs/FEATURES.md` says.
public enum GifArt: String, CaseIterable, Sendable {
    case gif
    case sticker

    /// Path segment of GIPHY's trending and search endpoints.
    var pfad: String { self == .gif ? "gifs" : "stickers" }
    public var recentSchluessel: String { self == .gif ? "messingno.gif.recentIDs" : "messingno.sticker.recentIDs" }
    public var singular: String { self == .gif ? "GIF" : "Sticker" }
    public var plural: String { self == .gif ? "GIFs" : "Sticker" }
}

/// One GIF as GIPHY returned it. Only metadata the picker displays is kept; no media and no rendition URLs
/// are persisted (the API terms forbid caching API responses or media).
public struct GifItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let rating: String
    public let creator: String?
    public let source: String?
    public let width: Int?
    public let height: Int?
    public let altText: String?
    public let previewURL: URL?
    public let renditions: [GifRendition]

    public init(id: String, title: String, rating: String, creator: String? = nil, source: String? = nil,
                width: Int? = nil, height: Int? = nil, altText: String? = nil,
                previewURL: URL? = nil, renditions: [GifRendition] = []) {
        self.id = id
        self.title = title
        self.rating = rating
        self.creator = creator
        self.source = source
        self.width = width
        self.height = height
        self.altText = altText
        self.previewURL = previewURL
        self.renditions = renditions
    }

    /// The API terms ask for creator or source attribution where GIPHY supplies it.
    public var attribution: String? {
        if let creator, !creator.isEmpty { return creator }
        if let source, !source.isEmpty { return source }
        return nil
    }

    /// What a screen reader announces for the tile.
    public var accessibilityLabel: String {
        var parts = [title.isEmpty ? "GIF" : title]
        if let attribution { parts.append("von \(attribution)") }
        return parts.joined(separator: ", ")
    }
}

/// One animated rendition of a GIF with the byte count GIPHY reports for it.
public struct GifRendition: Hashable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case fixedHeight = "fixed_height"
        case downsized
        case fixedWidth = "fixed_width"
        case original
        case fixedHeightSmall = "fixed_height_small"
        case fixedWidthSmall = "fixed_width_small"
        case downsizedMedium = "downsized_medium"
        /// GIPHY's small animated preview. Never sent: it is only there to animate a tile quickly.
        case previewGif = "preview_gif"

        /// Kinds the picker may animate. `preview_gif` is a real GIF; the small fixed renditions are too.
        public var isPreview: Bool {
            switch self {
            case .fixedWidthSmall, .fixedHeightSmall, .previewGif: true
            default: false
            }
        }
    }

    public let kind: Kind
    public let url: URL
    public let width: Int?
    public let height: Int?
    public let byteCount: Int?

    public init(kind: Kind, url: URL, width: Int? = nil, height: Int? = nil, byteCount: Int? = nil) {
        self.kind = kind
        self.url = url
        self.width = width
        self.height = height
        self.byteCount = byteCount
    }
}

/// Answers from GIPHY that the picker shows as its own quiet state.
public enum GifServiceError: Error, Equatable, Sendable {
    case offline
    case rateLimited
    case service
    case invalidResponse
}

/// Media URLs must stay on GIPHY itself; a response must never be able to point the app at another host.
enum GiphyMedia {
    static func url(_ raw: String) -> URL? {
        guard let url = URL(string: raw), url.scheme == "https",
              let host = url.host?.lowercased(),
              host == "giphy.com" || host.hasSuffix(".giphy.com") else { return nil }
        return url
    }
}

/// The two GIPHY endpoints the picker needs. Injected in tests and in the lab; the app uses `GiphyClient`.
public protocol GifService: Sendable {
    func trending(limit: Int) async throws -> [GifItem]
    func search(_ query: String, limit: Int) async throws -> [GifItem]
    func gifs(ids: [String]) async throws -> [GifItem]
}
