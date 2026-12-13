import Foundation
import ImageIO

/// Loads the chosen rendition. Injected in tests and in the lab.
public protocol GifDownloading: Sendable {
    func download(_ url: URL, maxBytes: Int) async throws -> Data
}

/// Direct download from GIPHY's media host with an ephemeral session: nothing is cached on disk.
public struct GifHTTPDownloader: GifDownloading {
    private let session: URLSession

    public init(session: URLSession = GifSender.mediaSession()) {
        self.session = session
    }

    public func download(_ url: URL, maxBytes: Int) async throws -> Data {
        guard GiphyMedia.url(url.absoluteString) != nil else { throw GifSendError.downloadFailed }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw GifSendError.downloadFailed
        }
        guard let http = response as? HTTPURLResponse, (200 ... 299).contains(http.statusCode) else {
            throw GifSendError.downloadFailed
        }
        // `data(for:)` reads the whole answer before this check. The URL is a GIPHY rendition chosen by
        // `GifRenditionChoice`, so the body is small; the cap is the last line of defence, not the first.
        guard data.count <= maxBytes else { throw GifSendError.tooLarge(data.count) }
        return data
    }
}

/// Turns a GIPHY item into a temporary `.gif` file for the existing animated-image send path.
public struct GifSender: Sendable {
    private let downloader: GifDownloading

    public init(downloader: GifDownloading = GifHTTPDownloader()) {
        self.downloader = downloader
    }

    /// No disk cache: the picker only shows and sends; it stores neither responses nor media.
    public static func mediaSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }

    /// `animiert: false` accepts a still sticker; a GIF must move, or GIPHY sent the wrong thing.
    public func prepare(_ item: GifItem, maxBytes: Int = GifRenditionChoice.maxSendBytes,
                        animiert: Bool = true) async throws -> URL {
        guard let rendition = GifRenditionChoice.choose(from: item, maxBytes: maxBytes) else {
            throw GifSendError.noGifRendition
        }
        let data = try await downloader.download(rendition.url, maxBytes: maxBytes)
        guard Self.isGIF(data), Self.frameCount(data) > (animiert ? 1 : 0) else { throw GifSendError.notAnimatedImage }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("giphy-\(item.id)-\(UUID().uuidString).gif")
        do {
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            throw GifSendError.downloadFailed
        }
        return url
    }

    public static func isGIF(_ data: Data) -> Bool {
        let magic = data.prefix(6)
        return magic == Data("GIF87a".utf8) || magic == Data("GIF89a".utf8)
    }

    public static func frameCount(_ data: Data) -> Int {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return 0 }
        return CGImageSourceGetCount(source)
    }
}
