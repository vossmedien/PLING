import Foundation

/// Talks to api.giphy.com directly from the client, as the API terms require.
///
/// Privacy rules for this client:
/// - Only trending, search and by-id calls exist. The picker calls them only while it is open.
/// - A search carries the user's search term and nothing else: no message text, room, contact or account.
/// - No `customer_id`, no random id and no analytics pingbacks: the API terms (23.5.2018) require attribution,
///   not analytics. The action-register endpoint is only a recommendation.
/// - `rating=pg-13` is the strictest setting the app allows.
public struct GiphyClient: GifService {
    public static let rating = "pg-13"
    public static let searchLimit = 50

    private let apiKey: String
    private let art: GifArt
    private let host: URL
    private let session: URLSession

    public init(apiKey: String, art: GifArt = .gif, session: URLSession = GiphyClient.ephemeralSession(),
                host: URL = URL(string: "https://api.giphy.com")!) {
        self.apiKey = apiKey
        self.art = art
        self.session = session
        self.host = host
    }

    /// No disk cache: media and API answers must not be stored by the app.
    public static func ephemeralSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.httpAdditionalHeaders = ["Accept": "application/json"]
        return URLSession(configuration: configuration)
    }

    public func trending(limit: Int = 24) async throws -> [GifItem] {
        guard let url = requestURL(path: "/v1/\(art.pfad)/trending",
                                   query: [URLQueryItem(name: "limit", value: String(clamped(limit)))]) else {
            throw GifServiceError.invalidResponse
        }
        return try await fetch(url)
    }

    public func search(_ query: String, limit: Int = 24) async throws -> [GifItem] {
        let term = Self.normalizedSearchTerm(query)
        guard !term.isEmpty else { return [] }
        guard let url = requestURL(path: "/v1/\(art.pfad)/search",
                                   query: [URLQueryItem(name: "q", value: term),
                                           URLQueryItem(name: "limit", value: String(clamped(limit)))]) else {
            throw GifServiceError.invalidResponse
        }
        return try await fetch(url)
    }

    public func gifs(ids: [String]) async throws -> [GifItem] {
        var seen = Set<String>()
        let unique = ids.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(100)
        guard !unique.isEmpty else { return [] }
        guard let url = requestURL(path: "/v1/gifs",
                                   query: [URLQueryItem(name: "ids", value: unique.joined(separator: ","))]) else {
            throw GifServiceError.invalidResponse
        }
        return try await fetch(url)
    }

    /// The complete request the picker sends. Kept internal so tests can prove which parameters exist.
    func requestURL(path: String, query: [URLQueryItem]) -> URL? {
        var components = URLComponents(url: host.appending(path: path), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "rating", value: Self.rating),
            URLQueryItem(name: "lang", value: "de"),
        ] + query
        return components?.url
    }

    private func clamped(_ limit: Int) -> Int { min(max(limit, 1), Self.searchLimit) }

    /// GIPHY caps a search term at 50 characters; the picker sends the term unchanged below that.
    static func normalizedSearchTerm(_ raw: String) -> String {
        String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(searchLimit))
    }

    private func fetch(_ url: URL) async throws -> [GifItem] {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(from: url)
        } catch let error as URLError {
            throw Self.map(error)
        } catch {
            throw GifServiceError.service
        }
        guard let http = response as? HTTPURLResponse else { throw GifServiceError.invalidResponse }
        switch http.statusCode {
        case 200 ... 299:
            break
        case 429:
            throw GifServiceError.rateLimited
        case 500 ... 599:
            throw GifServiceError.service
        default:
            throw GifServiceError.invalidResponse
        }
        do {
            let answer = try JSONDecoder().decode(GiphyAnswer.self, from: data)
            return answer.data.compactMap(GifItem.init(dto:))
        } catch {
            throw GifServiceError.invalidResponse
        }
    }

    static func map(_ error: URLError) -> GifServiceError {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
             .dnsLookupFailed, .timedOut, .dataNotAllowed:
            return .offline
        default:
            return .service
        }
    }
}

// MARK: - Wire format

private struct GiphyAnswer: Decodable {
    let data: [GifDTO]
}

private struct GifDTO: Decodable {
    let id: String
    let title: String?
    let rating: String?
    let username: String?
    let source_tld: String?
    let alt_text: String?
    let images: [String: RenditionDTO]?
}

private struct RenditionDTO: Decodable {
    let url: String?
    let width: String?
    let height: String?
    let size: String?
}

private extension GifItem {
    init?(dto: GifDTO) {
        guard !dto.id.isEmpty else { return nil }
        let renditions = GifRendition.Kind.allCases.compactMap { kind -> GifRendition? in
            guard let rendition = dto.images?[kind.rawValue],
                  let raw = rendition.url,
                  let url = GiphyMedia.url(raw) else { return nil }
            return GifRendition(kind: kind, url: url,
                                width: rendition.width.flatMap(Int.init),
                                height: rendition.height.flatMap(Int.init),
                                byteCount: rendition.size.flatMap(Int.init))
        }
        // The tile must animate: pick the smallest animation GIPHY offers, not the full `fixed_width` file.
        let byKind = Dictionary(renditions.map { ($0.kind, $0) }, uniquingKeysWith: { first, _ in first })
        let preview = GifPreviewChoice.order.compactMap { byKind[$0]?.url }.first
        self.init(id: dto.id,
                  title: dto.title ?? "",
                  rating: dto.rating ?? GiphyClient.rating,
                  creator: dto.username,
                  source: dto.source_tld,
                  width: dto.images?["original"]?.width.flatMap(Int.init),
                  height: dto.images?["original"]?.height.flatMap(Int.init),
                  altText: dto.alt_text,
                  previewURL: preview,
                  renditions: renditions)
    }
}
