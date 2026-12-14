import Foundation
import Observation

/// Why the picker cannot show a grid. Each case carries a quiet German wording; none of them fails silently.
public enum GifFailure: Equatable, Sendable {
    case missingKey
    case offline
    case rateLimited
    case service
    case other

    public var title: String {
        switch self {
        case .missingKey: "Kein GIPHY-Schlüssel"
        case .offline: "Keine Verbindung"
        case .rateLimited: "GIPHY nimmt gerade keine Anfragen an"
        case .service: "GIPHY antwortet nicht"
        case .other: "GIFs nicht verfügbar"
        }
    }

    public var message: String {
        switch self {
        case .missingKey:
            "Lege ~/.config/vossmedien/messingno/giphy-api-key an und baue die App neu. Ohne Schlüssel bleibt die GIF-Suche aus."
        case .offline:
            "Prüfe das Netz und versuche es noch einmal."
        case .rateLimited:
            "Das Stundenlimit ist erreicht. Später geht es wieder."
        case .service:
            "Versuche es gleich noch einmal."
        case .other:
            "Versuche es noch einmal."
        }
    }

    public var canRetry: Bool { self != .missingKey }
}

public enum GifBrowserState: Equatable, Sendable {
    case idle
    case loading
    case results([GifItem])
    case empty
    case failed(GifFailure)
}

/// The picker's whole logic, shared by Mac and iPhone.
///
/// GIPHY is contacted only from `opened()` and from a debounced search while the picker exists. The model is
/// created when the picker opens and released when it closes; nothing runs from ordinary typing in the composer.
@MainActor @Observable
public final class GifBrowserModel {
    public private(set) var state: GifBrowserState = .idle
    public private(set) var recents: [GifItem] = []
    public private(set) var sendingID: String?
    public private(set) var sendError: String?
    /// What the field shows. `updateQuery` starts the debounce; the composer's text never feeds this.
    public var query = ""

    public let isMissingKey: Bool
    public let art: GifArt
    public static let pageSize = 24

    @ObservationIgnored private var service: GifService?
    @ObservationIgnored private let recentsStore: RecentGifStore
    @ObservationIgnored private let downloader: GifDownloading
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var baseState: GifBrowserState = .idle
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var currentSearch = UUID()
    @ObservationIgnored private var didOpen = false

    public init(apiKey: String?, service: GifService? = nil, art: GifArt = .gif,
                recentsStore: RecentGifStore? = nil,
                downloader: GifDownloading = GifHTTPDownloader(),
                debounce: Duration = .milliseconds(350)) {
        if let service {
            self.service = service
            self.isMissingKey = false
        } else if let key = GiphyKey.normalized(apiKey) {
            self.service = GiphyClient(apiKey: key, art: art)
            self.isMissingKey = false
        } else {
            self.service = nil
            self.isMissingKey = true
        }
        self.art = art
        self.recentsStore = recentsStore ?? UserDefaultsRecentGifStore(key: art.recentSchluessel)
        self.downloader = downloader
        self.debounce = debounce
    }

    public var isBusy: Bool { sendingID != nil }

    /// Called once when the picker appears: trending plus the metadata of recently sent ids.
    public func opened() async {
        guard !didOpen else { return }
        didOpen = true
        sendError = nil
        guard !isMissingKey, let service else {
            state = .failed(.missingKey)
            baseState = state
            return
        }
        state = .loading
        let ids = recentsStore.ids()
        async let trendingResult = Self.load { try await service.trending(limit: Self.pageSize) }
        async let recentsResult = Self.load { ids.isEmpty ? [] : try await service.gifs(ids: ids) }
        let (trending, recentItems) = await (trendingResult, recentsResult)
        guard !Task.isCancelled else { return }
        if case let .success(items) = trending {
            recents = (try? recentItems.get()) ?? []
            baseState = items.isEmpty && recents.isEmpty ? .empty : .results(items)
        } else if case let .failure(error) = trending {
            baseState = .failed(Self.failure(error))
        }
        // The user may have started typing while trending was still loading. The search owns the grid then;
        // overwriting it here with the trending base would hide the field's result.
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            state = baseState
        }
    }

    /// The search field changed. Debounced; an empty field returns to the trending grid without another call.
    public func updateQuery(_ value: String) {
        query = value
        searchTask?.cancel()
        currentSearch = UUID()
        let id = currentSearch
        let term = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            state = baseState
            return
        }
        guard !isMissingKey else { return }
        let wait = debounce
        searchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self, self.currentSearch == id else { return }
            await self.performSearch(term, id: id)
        }
    }

    public func retry() async {
        sendError = nil
        guard !isMissingKey, let service else {
            state = .failed(.missingKey)
            return
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty {
            didOpen = false
            recents = []
            baseState = .idle
            await opened()
            _ = service
            return
        }
        currentSearch = UUID()
        await performSearch(term, id: currentSearch)
    }

    /// Downloads the chosen rendition and hands the file to the existing attachment sender.
    /// Records the id only after a successful send.
    public func send(_ item: GifItem, using deliver: (URL) async -> Bool) async -> Bool {
        guard sendingID == nil else { return false }
        sendingID = item.id
        sendError = nil
        defer { sendingID = nil }
        let sender = GifSender(downloader: downloader)
        var file: URL?
        defer { if let file { try? FileManager.default.removeItem(at: file) } }
        do {
            let prepared = try await sender.prepare(item, animiert: art == .gif)
            file = prepared
            guard await deliver(prepared) else {
                sendError = art == .gif ? "Das GIF konnte nicht gesendet werden." : "Der Sticker konnte nicht gesendet werden."
                return false
            }
            recentsStore.add(item.id)
            return true
        } catch let error as GifSendError {
            sendError = error.message(fuer: art)
            return false
        } catch {
            sendError = art == .gif ? "Das GIF konnte nicht geladen werden." : "Der Sticker konnte nicht geladen werden."
            return false
        }
    }

    /// Stops pending work when the picker closes; no request outlives the visible picker.
    public func closed() {
        searchTask?.cancel()
        searchTask = nil
        currentSearch = UUID()
    }

    private func performSearch(_ term: String, id: UUID) async {
        guard let service else { return }
        state = .loading
        do {
            let items = try await service.search(term, limit: Self.pageSize)
            guard !Task.isCancelled, currentSearch == id else { return }
            state = items.isEmpty ? .empty : .results(items)
        } catch {
            guard !Task.isCancelled, currentSearch == id else { return }
            state = .failed(Self.failure(error))
        }
    }

    private static func load(_ work: @Sendable () async throws -> [GifItem]) async -> Result<[GifItem], GifServiceError> {
        do {
            return .success(try await work())
        } catch let error as GifServiceError {
            return .failure(error)
        } catch {
            return .failure(.service)
        }
    }

    private static func failure(_ error: Error) -> GifFailure {
        switch error as? GifServiceError {
        case .offline: .offline
        case .rateLimited: .rateLimited
        case .service: .service
        case .invalidResponse: .other
        case nil: .other
        }
    }
}
