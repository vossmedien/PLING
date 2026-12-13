import Foundation
import MNCore

/// Reads the icon a web page names for itself: `apple-touch-icon`, the largest manifest icon, then the
/// largest `rel=icon`, then `/favicon.ico`. Only URLs on the service's own host are accepted, so no
/// third-party favicon service is ever asked.
public enum ServiceIconParser {
    struct Candidate {
        let url: URL
        let rank: Int
        let area: Int
    }

    /// All icon URLs of one page, best first. `manifest` is the body of the page's web app manifest, if any.
    public static func iconURLs(html: String, baseURL: URL, manifest: Data? = nil) -> [URL] {
        var candidates: [Candidate] = []
        for attributes in linkAttributes(in: html) {
            let rel = (attributes["rel"] ?? "").lowercased()
            let href = attributes["href"] ?? ""
            guard !href.isEmpty else { continue }
            let size = area(of: attributes["sizes"])
            if rel.contains("apple-touch-icon") {
                if let url = resolved(href, against: baseURL), isSameSite(url, as: baseURL) {
                    candidates.append(Candidate(url: url, rank: 0, area: size))
                }
            } else if rel.split(separator: " ").contains("icon") {
                if let url = resolved(href, against: baseURL), isSameSite(url, as: baseURL) {
                    candidates.append(Candidate(url: url, rank: 2, area: size))
                }
            }
        }
        if let manifest {
            for (url, size) in manifestIcons(manifest, baseURL: baseURL) {
                candidates.append(Candidate(url: url, rank: 1, area: size))
            }
        }
        if let fallback = resolved("/favicon.ico", against: baseURL), isSameSite(fallback, as: baseURL) {
            candidates.append(Candidate(url: fallback, rank: 3, area: 0))
        }
        var seen = Set<String>()
        return candidates
            .sorted { ($0.rank, -$0.area, $0.url.absoluteString) < ($1.rank, -$1.area, $1.url.absoluteString) }
            .compactMap { candidate in
                guard seen.insert(candidate.url.absoluteString).inserted else { return nil }
                return candidate.url
            }
    }

    /// The web app manifest the page names, if it is on the same host.
    public static func manifestURL(html: String, baseURL: URL) -> URL? {
        for attributes in linkAttributes(in: html) {
            let rel = (attributes["rel"] ?? "").lowercased()
            guard rel.split(separator: " ").contains("manifest"), let href = attributes["href"],
                  let url = resolved(href, against: baseURL), isSameSite(url, as: baseURL) else { continue }
            return url
        }
        return nil
    }

    /// The largest icon entries of a manifest, best first.
    public static func manifestIcons(_ data: Data, baseURL: URL) -> [(URL, Int)] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let icons = object["icons"] as? [[String: Any]] else { return [] }
        return icons.compactMap { icon -> (URL, Int)? in
            guard let src = icon["src"] as? String, let url = resolved(src, against: baseURL),
                  isSameSite(url, as: baseURL) else { return nil }
            return (url, area(of: icon["sizes"] as? String))
        }.sorted { first, second in
            if first.1 != second.1 { return first.1 > second.1 }
            return first.0.absoluteString < second.0.absoluteString
        }
    }

    /// Whether a URL belongs to the service itself: same host or a subdomain, and no downgrade.
    public static func isSameSite(_ url: URL, as base: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), let baseHost = base.host?.lowercased() else { return false }
        guard host == baseHost || host.hasSuffix("." + baseHost) else { return false }
        let baseScheme = base.scheme?.lowercased() ?? "https"
        return baseScheme == "http" || scheme == "https"
    }

    // MARK: - Parsing helpers

    private static func linkAttributes(in html: String) -> [[String: String]] {
        guard let tag = try? NSRegularExpression(pattern: "<link\\b[^>]*>", options: [.caseInsensitive]) else { return [] }
        let range = NSRange(html.startIndex..., in: html)
        return tag.matches(in: html, range: range).compactMap { match in
            guard let tagRange = Range(match.range, in: html) else { return nil }
            return attributes(in: String(html[tagRange]))
        }
    }

    private static func attributes(in tag: String) -> [String: String] {
        guard let regex = try? NSRegularExpression(
            pattern: "([A-Za-z_:][-A-Za-z0-9_:.]*)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'>]+))") else { return [:] }
        var result: [String: String] = [:]
        let range = NSRange(tag.startIndex..., in: tag)
        for match in regex.matches(in: tag, range: range) {
            guard let nameRange = Range(match.range(at: 1), in: tag) else { continue }
            let name = tag[nameRange].lowercased()
            let value = (2...4).compactMap { index -> String? in
                guard match.range(at: index).location != NSNotFound,
                      let range = Range(match.range(at: index), in: tag) else { return nil }
                return String(tag[range])
            }.first ?? ""
            result[name] = value
        }
        return result
    }

    private static func area(of sizes: String?) -> Int {
        guard let sizes = sizes?.lowercased(), !sizes.isEmpty else { return 0 }
        if sizes.contains("any") { return 1024 * 1024 }
        return sizes.split(separator: " ").compactMap { entry -> Int? in
            let parts = entry.split(separator: "x")
            guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]) else { return nil }
            return width * height
        }.max() ?? 0
    }

    private static func resolved(_ href: String, against base: URL) -> URL? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.lowercased().hasPrefix("data:") else { return nil }
        return URL(string: trimmed, relativeTo: base)?.absoluteURL
    }
}

#if os(macOS)
import AppKit

/// The icon of one self-hosted web account. It is fetched once from the service's own page, kept in that
/// account's cache directory and shown on the account tile; without one the tile keeps the neutral globe.
@MainActor
public final class ServiceIconStore {
    public static let shared = ServiceIconStore()

    private var icons: [UUID: NSImage] = [:]
    private var attempted: Set<UUID> = []
    private let directory: URL
    private let session: URLSession

    /// `directory` and `session` are injectable for the lab; the app uses the account-wide cache.
    public init(directory: URL? = nil, session: URLSession? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PlingSource/ServiceIcons", isDirectory: true)
        self.directory = base
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.timeoutIntervalForRequest = 6
            configuration.timeoutIntervalForResource = 10
            self.session = URLSession(configuration: configuration)
        }
    }

    /// The cached icon, if this account already has one.
    public func cachedIcon(for account: Account) -> NSImage? {
        if let icon = icons[account.id] { return icon }
        guard let data = try? Data(contentsOf: iconFile(account.id)), let image = NSImage(data: data) else { return nil }
        icons[account.id] = image
        return image
    }

    /// Loads the page's own icon once. Only `custom` accounts need this; a catalog service has its brand asset.
    public func icon(for account: Account) async -> NSImage? {
        if let icon = cachedIcon(for: account) { return icon }
        guard account.serviceID == "custom", !attempted.contains(account.id) else { return nil }
        attempted.insert(account.id)
        if let marker = try? FileManager.default.attributesOfItem(atPath: noIconFile(account.id).path),
           let date = marker[.modificationDate] as? Date,
           Date().timeIntervalSince(date) < 7 * 24 * 60 * 60 {
            return nil
        }
        guard let page = account.url ?? account.service?.webURL,
              let scheme = page.scheme?.lowercased(),
              scheme == "https" || Account.allowsCleartext(page) else { return nil }

        guard let html = await text(from: page, limit: 512 * 1024) else { return nil }
        var manifest: Data?
        if let manifestURL = ServiceIconParser.manifestURL(html: html, baseURL: page) {
            manifest = await data(from: manifestURL, limit: 256 * 1024)
        }
        for candidate in ServiceIconParser.iconURLs(html: html, baseURL: page, manifest: manifest) {
            guard let body = await data(from: candidate, limit: 2 * 1024 * 1024),
                  let image = NSImage(data: body) else { continue }
            store(body, for: account.id)
            icons[account.id] = image
            return image
        }
        markNoIcon(account.id)
        return nil
    }

    /// Removes the cached icon together with the account.
    public func remove(for accountID: UUID) {
        icons[accountID] = nil
        attempted.remove(accountID)
        try? FileManager.default.removeItem(at: accountDirectory(accountID))
    }

    // MARK: - Cache

    private func accountDirectory(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func iconFile(_ id: UUID) -> URL { accountDirectory(id).appendingPathComponent("icon") }
    private func noIconFile(_ id: UUID) -> URL { accountDirectory(id).appendingPathComponent("none") }

    private func store(_ data: Data, for id: UUID) {
        let directory = accountDirectory(id)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: iconFile(id), options: .atomic)
        try? FileManager.default.removeItem(at: noIconFile(id))
    }

    private func markNoIcon(_ id: UUID) {
        let directory = accountDirectory(id)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data().write(to: noIconFile(id), options: .atomic)
    }

    private func text(from url: URL, limit: Int) async -> String? {
        guard let body = await data(from: url, limit: limit) else { return nil }
        return String(data: body, encoding: .utf8)
    }

    private func data(from url: URL, limit: Int) async -> Data? {
        guard url.scheme?.lowercased() == "https" || Account.allowsCleartext(url) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("text/html,application/xhtml+xml,application/json,image/*", forHTTPHeaderField: "Accept")
        guard let (body, response) = try? await session.data(for: request, delegate: SameSiteRedirectGuard(base: url)),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return body.count <= limit ? body : nil
    }
}
#endif
