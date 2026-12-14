import Foundation
import Testing
@testable import MNCore
@testable import MNWeb
#if os(macOS)
import AppKit
#endif

@Suite struct ServiceIconParserTests {
    private let base = URL(string: "https://dienst.example/nextcloud/")!

    @Test func appleTouchIconComesFirst() {
        let html = """
        <link rel="icon" sizes="32x32" href="/klein.png">
        <link rel="apple-touch-icon" sizes="180x180" href="/gross.png">
        """
        let urls = ServiceIconParser.iconURLs(html: html, baseURL: base)
        #expect(urls.first?.absoluteString == "https://dienst.example/gross.png")
        #expect(urls.contains(URL(string: "https://dienst.example/klein.png")!))
    }

    @Test func largestManifestIconWins() {
        let manifest = Data(#"{"icons":[{"src":"/i48.png","sizes":"48x48"},{"src":"/i512.png","sizes":"512x512"}]}"#.utf8)
        let html = #"<link rel="manifest" href="/site.webmanifest">"#
        let urls = ServiceIconParser.iconURLs(html: html, baseURL: base, manifest: manifest)
        #expect(urls.first?.absoluteString == "https://dienst.example/i512.png")
        #expect(ServiceIconParser.manifestURL(html: html, baseURL: base)?.absoluteString == "https://dienst.example/site.webmanifest")
    }

    @Test func relativePathsFollowThePage() {
        let html = #"<link rel="apple-touch-icon" href="bilder/touch.png">"#
        #expect(ServiceIconParser.iconURLs(html: html, baseURL: base).first?.absoluteString
                == "https://dienst.example/nextcloud/bilder/touch.png")
    }

    @Test func foreignHostsAreNeverAsked() {
        let html = """
        <link rel="apple-touch-icon" href="https://cdn.fremd.example/x.png">
        <link rel="icon" href="//favicon.dritter.example/y.ico">
        """
        let urls = ServiceIconParser.iconURLs(html: html, baseURL: base)
        #expect(urls == [URL(string: "https://dienst.example/favicon.ico")!])
        #expect(!ServiceIconParser.isSameSite(URL(string: "https://cdn.fremd.example/x.png")!, as: base))
        #expect(ServiceIconParser.isSameSite(URL(string: "https://sub.dienst.example/x.png")!, as: base))
    }

    @Test func noIconFallsBackToFaviconICO() {
        let urls = ServiceIconParser.iconURLs(html: "<html><head></head></html>", baseURL: base)
        #expect(urls == [URL(string: "https://dienst.example/favicon.ico")!])
    }
}

#if os(macOS)
/// Serves one invented page and its icon; no real service is contacted.
private final class IconURLProtocol: URLProtocol {
    nonisolated(unsafe) static var requests = 0
    nonisolated(unsafe) static var html = ""
    nonisolated(unsafe) static var icon = Data()
    nonisolated(unsafe) static var iconStatus = 200

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests += 1
        let path = request.url?.path ?? ""
        let status: Int
        let type: String
        let body: Data
        if path == "/" {
            status = 200; type = "text/html"; body = Data(Self.html.utf8)
        } else if path == "/icon.png" {
            status = Self.iconStatus; type = "image/png"; body = Self.icon
        } else {
            status = 404; type = "text/plain"; body = Data("nicht da".utf8)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": type])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
@Suite(.serialized) struct ServiceIconStoreTests {
    /// One transparent 1×1 PNG; enough for `NSImage` to decode.
    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!

    private func account() -> Account {
        Account(serviceID: "custom", displayName: "Erfundener Dienst", url: URL(string: "https://dienst.example/")!)
    }

    private func store(_ directory: URL) -> (ServiceIconStore, URLSession) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IconURLProtocol.self]
        let session = URLSession(configuration: configuration)
        return (ServiceIconStore(directory: directory, session: session), session)
    }

    @Test func loadsThePageIconOnceAndKeepsIt() async throws {
        IconURLProtocol.requests = 0
        IconURLProtocol.html = #"<link rel="apple-touch-icon" href="/icon.png">"#
        IconURLProtocol.icon = Self.png
        IconURLProtocol.iconStatus = 200
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("icons-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (store, session) = store(directory)
        defer { session.invalidateAndCancel() }
        let account = account()

        let first = await store.icon(for: account)
        #expect(first != nil)
        #expect(IconURLProtocol.requests == 2)
        #expect(FileManager.default.fileExists(atPath: directory
            .appendingPathComponent(account.id.uuidString)
            .appendingPathComponent("icon").path))
        let second = await store.icon(for: account)
        #expect(second != nil)
        #expect(IconURLProtocol.requests == 2, "Der zweite Aufruf liest den Cache")
    }

    @Test func noIconLeavesTheGlobeAndWritesAMarker() async throws {
        IconURLProtocol.requests = 0
        IconURLProtocol.html = "<html><head></head></html>"
        IconURLProtocol.iconStatus = 404
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("icons-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (store, session) = store(directory)
        defer { session.invalidateAndCancel() }
        let account = account()

        let result = await store.icon(for: account)
        #expect(result == nil)
        #expect(FileManager.default.fileExists(atPath: directory
            .appendingPathComponent(account.id.uuidString)
            .appendingPathComponent("none").path))
    }

    @Test func catalogServicesUseTheirBrandAndAreNeverFetched() async {
        IconURLProtocol.requests = 0
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("icons-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (store, session) = store(directory)
        defer { session.invalidateAndCancel() }
        let nextcloud = Account(serviceID: "nextcloud", displayName: "Wolke",
                                url: URL(string: "https://cloud.example/")!)
        let result = await store.icon(for: nextcloud)
        #expect(result == nil)
        #expect(IconURLProtocol.requests == 0)
    }
}
#endif
