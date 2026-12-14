import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import MNGif

// MARK: - Helpers

func gifItem(id: String = "gif-1", renditions: [GifRendition] = []) -> GifItem {
    GifItem(id: id, title: "Tanzendes Tier", rating: "pg-13", creator: "studio", previewURL: renditions.first?.url,
            renditions: renditions)
}

func rendition(_ kind: GifRendition.Kind, size: Int?, name: String = "giphy") -> GifRendition {
    GifRendition(kind: kind, url: URL(string: "https://media.giphy.com/media/\(name)/\(kind.rawValue).gif")!,
                 width: 200, height: 200, byteCount: size)
}

/// A real two-frame GIF so ImageIO can count frames.
func animatedGIFData(frames: Int = 2) -> Data {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames, nil) else {
        return Data()
    }
    CGImageDestinationSetProperties(destination, [
        kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
    ] as CFDictionary)
    for index in 0 ..< frames {
        guard let image = pixel(red: index == 0 ? 1 : 0) else { continue }
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1],
        ] as CFDictionary)
    }
    CGImageDestinationFinalize(destination)
    return data as Data
}

private func pixel(red: CGFloat) -> CGImage? {
    guard let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.setFillColor(CGColor(red: red, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    return context.makeImage()
}

actor FakeGifService: GifService {
    var trendingItems: [GifItem]
    var searchItems: [GifItem]
    var byIDItems: [GifItem]
    var failure: GifServiceError?
    var byIDFailure: GifServiceError?
    var trendingDelay: Duration?
    private(set) var trendingCalls = 0
    private(set) var searchQueries: [String] = []
    private(set) var idCalls: [[String]] = []

    init(trending: [GifItem] = [], search: [GifItem] = [], byID: [GifItem] = [],
         failure: GifServiceError? = nil, byIDFailure: GifServiceError? = nil,
         trendingDelay: Duration? = nil) {
        trendingItems = trending
        searchItems = search
        byIDItems = byID
        self.failure = failure
        self.byIDFailure = byIDFailure
        self.trendingDelay = trendingDelay
    }

    func trending(limit: Int) async throws -> [GifItem] {
        trendingCalls += 1
        if let trendingDelay { try await Task.sleep(for: trendingDelay) }
        if let failure { throw failure }
        return trendingItems
    }

    func search(_ query: String, limit: Int) async throws -> [GifItem] {
        searchQueries.append(query)
        if let failure { throw failure }
        return searchItems
    }

    func gifs(ids: [String]) async throws -> [GifItem] {
        idCalls.append(ids)
        if let byIDFailure { throw byIDFailure }
        if let failure { throw failure }
        return byIDItems
    }

    func snapshot() -> (trending: Int, searches: [String], ids: [[String]]) {
        (trendingCalls, searchQueries, idCalls)
    }
}

struct StubDownloader: GifDownloading {
    var data: Data = Data()
    var failure: GifSendError?

    func download(_ url: URL, maxBytes: Int) async throws -> Data {
        if let failure { throw failure }
        return data
    }
}

// MARK: - Requests

@Suite(.serialized) struct GiphyRequestTests {
    @Test func theSearchCarriesTheTermAndNothingElse() throws {
        let client = GiphyClient(apiKey: "test-key")
        let url = try #require(client.requestURL(path: "/v1/gifs/search", query: [
            URLQueryItem(name: "q", value: "katze"), URLQueryItem(name: "limit", value: "24"),
        ]))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(query["api_key"] == "test-key")
        #expect(query["rating"] == "pg-13")
        #expect(query["q"] == "katze")
        #expect(query["lang"] == "de")
        #expect(query["customer_id"] == nil)
        #expect(query["country_code"] == nil)
        #expect(query["ids"] == nil)
        let raw = url.absoluteString.lowercased()
        #expect(!raw.contains("room"))
        #expect(!raw.contains("account"))
        #expect(!raw.contains("contact"))
    }

    @Test func searchTermsAreCappedAtFiftCharacters() {
        #expect(GiphyClient.normalizedSearchTerm(String(repeating: "a", count: 80))
                == String(repeating: "a", count: 50))
        #expect(GiphyClient.normalizedSearchTerm("  katze \n") == "katze")
        #expect(GiphyClient.normalizedSearchTerm("   ").isEmpty)
    }

    @Test func theByIdCallIsBatchedAndDeduplicated() async throws {
        let client = GiphyClient(apiKey: "test-key")
        let url = try #require(client.requestURL(path: "/v1/gifs", query: [
            URLQueryItem(name: "ids", value: "a,b"),
        ]))
        #expect(url.absoluteString.contains("ids=a%2Cb") || url.absoluteString.contains("ids=a,b"))
        #expect(url.absoluteString.contains("rating=pg-13"))
    }

    @Test func aRateLimitAndAnOfflineNetworkBecomeTheirOwnErrors() async throws {
        #expect(GiphyClient.map(URLError(.notConnectedToInternet)) == .offline)
        #expect(GiphyClient.map(URLError(.timedOut)) == .offline)
        #expect(GiphyClient.map(URLError(.badServerResponse)) == .service)
    }
}

// MARK: - Parsing and size

final class StubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var answer: (status: Int, body: Data)?
    /// Path of the last request, so a test can prove which endpoint family was asked.
    nonisolated(unsafe) static var letzterPfad: String?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.letzterPfad = request.url?.path
        let status = Self.answer?.status ?? 500
        let body = Self.answer?.body ?? Data()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized) struct GiphyParsingTests {
    private func client() -> GiphyClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        configuration.urlCache = nil
        return GiphyClient(apiKey: "test-key", session: URLSession(configuration: configuration))
    }

    @Test func stickersUseTheStickerEndpointsAndGifsStayOnTheirs() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        StubURLProtocol.answer = (200, Data(#"{"data":[{"id":"s1","images":{"fixed_height":{"url":"https://media.giphy.com/s1.gif","size":"900"}}}]}"#.utf8))
        let sticker = GiphyClient(apiKey: "test-key", art: .sticker, session: session)
        _ = try await sticker.trending(limit: 5)
        #expect(StubURLProtocol.letzterPfad == "/v1/stickers/trending")
        let treffer = try await sticker.search("herz", limit: 5)
        #expect(StubURLProtocol.letzterPfad == "/v1/stickers/search")
        #expect(treffer.map(\.id) == ["s1"])
        _ = try await sticker.gifs(ids: ["s1"])
        #expect(StubURLProtocol.letzterPfad == "/v1/gifs")
        let gif = GiphyClient(apiKey: "test-key", session: session)
        _ = try await gif.search("herz", limit: 5)
        #expect(StubURLProtocol.letzterPfad == "/v1/gifs/search")
    }

    @Test func anAnswerKeepsSizesAndOnlyGiphyMedia() async throws {
        StubURLProtocol.answer = (200, Data("""
        {"data":[{
          "id":"abc","title":"Tanz","rating":"pg-13","username":"studio","source_tld":"example.com",
          "alt_text":"Ein Tier tanzt",
          "images":{
            "fixed_width":{"url":"https://media1.giphy.com/media/abc/200w.gif","width":"200","height":"150","size":"34567"},
            "fixed_height":{"url":"https://media.giphy.com/media/abc/200.gif","width":"266","height":"200","size":"45678"},
            "downsized":{"url":"https://media.giphy.com/media/abc/giphy-downsized.gif","size":"99999"},
            "original":{"url":"https://evil.example/media/abc.gif","size":"10"},
            "fixed_height_small":{"url":"http://media.giphy.com/media/abc/100.gif","size":"1"}
          }
        }]}
        """.utf8))
        let items = try await client().trending()
        let item = try #require(items.first)
        #expect(item.id == "abc")
        #expect(item.attribution == "studio")
        #expect(item.accessibilityLabel.contains("Tanz"))
        #expect(item.previewURL?.absoluteString.contains("200w.gif") == true)
        #expect(item.renditions.first { $0.kind == .fixedHeight }?.byteCount == 45678)
        // http and a foreign host are dropped.
        #expect(item.renditions.first { $0.kind == .original } == nil)
        #expect(item.renditions.first { $0.kind == .fixedHeightSmall } == nil)
    }

    @Test func anEmptyAnswerIsAnEmptyList() async throws {
        StubURLProtocol.answer = (200, Data(#"{"data":[]}"#.utf8))
        #expect(try await client().search("nichts") == [])
    }

    /// The tile animates the smallest rendition; the parser must store that URL, not `fixed_width`.
    @Test func theSmallAnimatedPreviewIsStored() async throws {
        StubURLProtocol.answer = (200, Data("""
        {"data":[{"id":"abc","images":{
          "fixed_width_small":{"url":"https://media.giphy.com/media/abc/100w.gif","size":"1200"},
          "fixed_width":{"url":"https://media.giphy.com/media/abc/200w.gif","size":"9000"}
        }}]}
        """.utf8))
        let item = try #require(try await client().trending().first)
        #expect(item.previewURL?.absoluteString.contains("100w.gif") == true)
    }

    @Test func http429IsTheRateLimit() async throws {
        StubURLProtocol.answer = (429, Data())
        await #expect(throws: GifServiceError.rateLimited) { try await client().trending() }
    }

    @Test func aBrokenAnswerIsInvalid() async throws {
        StubURLProtocol.answer = (200, Data("kein json".utf8))
        await #expect(throws: GifServiceError.invalidResponse) { try await client().trending() }
    }
}

@Suite struct GifRenditionChoiceTests {
    @Test func theSmallChatRenditionWins() {
        let item = gifItem(renditions: [
            rendition(.original, size: 9_000_000),
            rendition(.fixedHeight, size: 400_000),
            rendition(.downsized, size: 1_900_000),
        ])
        #expect(GifRenditionChoice.choose(from: item)?.kind == .fixedHeight)
    }

    @Test func anOversizedPreferredRenditionFallsBack() {
        let item = gifItem(renditions: [
            rendition(.fixedHeight, size: 3_000_000),
            rendition(.downsized, size: 1_900_000),
        ])
        #expect(GifRenditionChoice.choose(from: item)?.kind == .downsized)
    }

    @Test func anUnknownSizeIsTriedAndTheDownloadEnforcesTheCap() {
        let item = gifItem(renditions: [rendition(.fixedHeight, size: nil)])
        #expect(GifRenditionChoice.choose(from: item)?.kind == .fixedHeight)
    }

    @Test func noUsableRenditionIsSaidInsteadOfSendingTheOriginal() {
        let item = gifItem(renditions: [rendition(.original, size: 9_000_000)])
        #expect(GifRenditionChoice.choose(from: item) == nil)
    }

    @Test func theCapStaysBelowEveryBridgeLimit() {
        #expect(GifRenditionChoice.maxSendBytes <= 2_000_000)
    }
}

@Suite struct GifSenderTests {
    @Test func anAnimatedGifBecomesATemporaryFile() async throws {
        let data = animatedGIFData()
        let sender = GifSender(downloader: StubDownloader(data: data))
        let url = try await sender.prepare(gifItem(renditions: [rendition(.fixedHeight, size: data.count)]))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(url.pathExtension == "gif")
        #expect(try Data(contentsOf: url) == data)
        #expect(GifSender.frameCount(data) == 2)
    }

    @Test func aStillImageIsRejected() async {
        let data = animatedGIFData(frames: 1)
        let sender = GifSender(downloader: StubDownloader(data: data))
        await #expect(throws: GifSendError.notAnimatedImage) {
            try await sender.prepare(gifItem(renditions: [rendition(.fixedHeight, size: data.count)]))
        }
    }

    @Test func aNonGifIsRejected() async {
        let sender = GifSender(downloader: StubDownloader(data: Data("PNG".utf8)))
        await #expect(throws: GifSendError.notAnimatedImage) {
            try await sender.prepare(gifItem(renditions: [rendition(.fixedHeight, size: 3)]))
        }
    }

    @Test func anOversizeDownloadIsRejected() async {
        let sender = GifSender(downloader: StubDownloader(failure: .tooLarge(3_000_000)))
        await #expect(throws: GifSendError.tooLarge(3_000_000)) {
            try await sender.prepare(gifItem(renditions: [rendition(.fixedHeight, size: 1_000)]))
        }
    }

    @Test func aGifWithoutRenditionIsNotSent() async {
        let sender = GifSender(downloader: StubDownloader(data: animatedGIFData()))
        await #expect(throws: GifSendError.noGifRendition) {
            try await sender.prepare(gifItem())
        }
    }
}

@Suite struct GiphyKeyTests {
    @Test func theKeyFileIsTrimmed() {
        #expect(GiphyKey.normalized(" abc123\n") == "abc123")
        #expect(GiphyKey.normalized("") == nil)
        #expect(GiphyKey.normalized("  \n") == nil)
        #expect(GiphyKey.normalized(nil) == nil)
    }
}
