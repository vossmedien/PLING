import Foundation

/// Remembers which GIFs the user sent. Only GIPHY ids are stored: no media, no rendition URLs, no API answer.
/// The picker asks GIPHY for the metadata again when it opens, which keeps the local list small and compliant.
public protocol RecentGifStore: AnyObject {
    func ids() -> [String]
    func add(_ id: String)
}

public final class UserDefaultsRecentGifStore: RecentGifStore, @unchecked Sendable {
    public static let limit = 12
    private let key: String
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard, key: String = GifArt.gif.recentSchluessel) {
        self.defaults = defaults
        self.key = key
    }

    public func ids() -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    public func add(_ id: String) {
        guard !id.isEmpty else { return }
        var list = ids().filter { $0 != id }
        list.insert(id, at: 0)
        defaults.set(Array(list.prefix(Self.limit)), forKey: key)
    }
}

/// In-memory store for tests and the lab.
public final class MemoryRecentGifStore: RecentGifStore, @unchecked Sendable {
    private var list: [String] = []
    public init(_ ids: [String] = []) { list = ids }
    public func ids() -> [String] { list }
    public func add(_ id: String) {
        guard !id.isEmpty else { return }
        list.removeAll { $0 == id }
        list.insert(id, at: 0)
        list = Array(list.prefix(UserDefaultsRecentGifStore.limit))
    }
}
