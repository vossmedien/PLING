import Foundation
import Testing
@testable import MNGif

@Suite struct GifBrowserModelTests {
    /// Waits for the condition instead of a fixed sleep; the bound is only a hang guard.
    private func warte(bis bedingung: @escaping @MainActor () async -> Bool) async {
        let ende = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < ende {
            if await bedingung() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test @MainActor func nothingIsAskedBeforeThePickerOpens() async {
        let service = FakeGifService(trending: [gifItem()])
        _ = GifBrowserModel(apiKey: "key", service: service)
        let calls = await service.snapshot()
        #expect(calls.trending == 0)
        #expect(calls.searches.isEmpty)
        #expect(calls.ids.isEmpty)
    }

    @Test @MainActor func openingLoadsTrendingAndTheRecentsById() async {
        let store = MemoryRecentGifStore(["alt-1"])
        let service = FakeGifService(trending: [gifItem(id: "neu")], byID: [gifItem(id: "alt-1")])
        let model = GifBrowserModel(apiKey: "key", service: service, recentsStore: store)
        await model.opened()
        #expect(model.state == .results([gifItem(id: "neu")]))
        #expect(model.recents.map(\.id) == ["alt-1"])
        let calls = await service.snapshot()
        #expect(calls.trending == 1)
        #expect(calls.ids == [["alt-1"]])
    }

    @Test @MainActor func openingTwiceStaysWithOneCall() async {
        let service = FakeGifService(trending: [gifItem()])
        let model = GifBrowserModel(apiKey: "key", service: service)
        await model.opened()
        await model.opened()
        #expect(await service.snapshot().trending == 1)
    }

    /// The user can type before trending arrives; the late trending answer must not replace the search result.
    @Test @MainActor func typingWhileTrendingLoadsKeepsTheSearchResult() async throws {
        let service = FakeGifService(trending: [gifItem(id: "trending")],
                                     search: [gifItem(id: "treffer")],
                                     trendingDelay: .milliseconds(300))
        let model = GifBrowserModel(apiKey: "key", service: service, debounce: .zero)
        let opening = Task { await model.opened() }
        model.updateQuery("katze")
        await warte { model.state == .results([gifItem(id: "treffer")]) }
        #expect(model.state == .results([gifItem(id: "treffer")]))
        await opening.value
        #expect(model.state == .results([gifItem(id: "treffer")]))
    }

    @Test @MainActor func aMissingKeyIsSaidWithoutACall() async {
        let service = FakeGifService(trending: [gifItem()])
        let model = GifBrowserModel(apiKey: nil, service: nil)
        await model.opened()
        #expect(model.state == .failed(.missingKey))
        #expect(model.isMissingKey)
        #expect(await service.snapshot().trending == 0)
    }

    @Test @MainActor func anEmptyGridIsSaid() async {
        let model = GifBrowserModel(apiKey: "key", service: FakeGifService())
        await model.opened()
        #expect(model.state == .empty)
    }

    @Test @MainActor func theSearchWaitsForTheTypingPause() async throws {
        let service = FakeGifService(trending: [gifItem()], search: [gifItem(id: "treffer")])
        let model = GifBrowserModel(apiKey: "key", service: service, debounce: .milliseconds(40))
        await model.opened()
        model.updateQuery("k")
        model.updateQuery("ka")
        model.updateQuery("katze")
        // Before the pause nothing went out.
        #expect(await service.snapshot().searches.isEmpty)
        await warte { await service.snapshot().searches == ["katze"] }
        #expect(await service.snapshot().searches == ["katze"])
        #expect(model.state == .results([gifItem(id: "treffer")]))
    }

    @Test @MainActor func clearingTheFieldReturnsToTrendingWithoutACall() async throws {
        let trending = [gifItem(id: "trending")]
        let service = FakeGifService(trending: trending, search: [gifItem(id: "treffer")])
        let model = GifBrowserModel(apiKey: "key", service: service, debounce: .milliseconds(20))
        await model.opened()
        model.updateQuery("katze")
        await warte { await service.snapshot().searches == ["katze"] }
        model.updateQuery("")
        #expect(model.state == .results(trending))
        // Clearing must not start another search; give several debounce periods the chance to prove it.
        try await Task.sleep(for: .seconds(1))
        #expect(await service.snapshot().searches == ["katze"])
    }

    @Test @MainActor func aClosedPickerStopsTheDebounce() async throws {
        let service = FakeGifService(trending: [gifItem()])
        let model = GifBrowserModel(apiKey: "key", service: service, debounce: .milliseconds(40))
        await model.opened()
        model.updateQuery("katze")
        model.closed()
        // A cancelled debounce must stay cancelled; the wait simply gives it ample time to fire if it were not.
        try await Task.sleep(for: .seconds(1))
        #expect(await service.snapshot().searches.isEmpty)
    }

    @Test @MainActor func anEmptyAnswerIsSaid() async throws {
        let service = FakeGifService(trending: [gifItem()], search: [])
        let model = GifBrowserModel(apiKey: "key", service: service, debounce: .milliseconds(20))
        await model.opened()
        model.updateQuery("nichts")
        await warte { model.state == .empty }
        #expect(model.state == .empty)
    }

    @Test @MainActor func aRateLimitIsSaidQuietly() async {
        let model = GifBrowserModel(apiKey: "key", service: FakeGifService(failure: .rateLimited))
        await model.opened()
        #expect(model.state == .failed(.rateLimited))
    }

    @Test @MainActor func anOfflineNetworkIsSaidQuietly() async {
        let model = GifBrowserModel(apiKey: "key", service: FakeGifService(failure: .offline))
        await model.opened()
        #expect(model.state == .failed(.offline))
    }

    @Test @MainActor func aFailedRecentsCallDoesNotHideTrending() async {
        let service = FakeGifService(trending: [gifItem(id: "neu")], byIDFailure: .service)
        let model = GifBrowserModel(apiKey: "key", service: service, recentsStore: MemoryRecentGifStore(["alt"]))
        await model.opened()
        #expect(model.state == .results([gifItem(id: "neu")]))
        #expect(model.recents.isEmpty)
    }

    @Test @MainActor func sendingUsesThePreparedFileAndRemembersTheId() async throws {
        let data = animatedGIFData()
        let store = MemoryRecentGifStore()
        let service = FakeGifService(trending: [gifItem(renditions: [rendition(.fixedHeight, size: data.count)])])
        let item = gifItem(id: "gemerkt", renditions: [rendition(.fixedHeight, size: data.count)])
        let model = GifBrowserModel(apiKey: "key", service: service, recentsStore: store,
                                    downloader: StubDownloader(data: data))
        await model.opened()
        var deliveredGIF = false
        let ok = await model.send(item) { url in
            deliveredGIF = (try? GifSender.frameCount(Data(contentsOf: url))) == 2
            return true
        }
        #expect(ok)
        #expect(deliveredGIF)
        #expect(store.ids() == ["gemerkt"])
        #expect(model.sendingID == nil)
    }

    /// A sticker is searched and sent like a GIF but goes out as a picture; a still one is allowed, and its
    /// recently-sent list is its own.
    @Test @MainActor func aStickerGoesOutAsAPictureAndHasItsOwnRecents() async throws {
        let still = animatedGIFData(frames: 1)
        let item = gifItem(id: "herz", renditions: [rendition(.fixedHeight, size: still.count)])
        let stickerStore = MemoryRecentGifStore()
        let sticker = GifBrowserModel(apiKey: "key", service: FakeGifService(search: [item]), art: .sticker,
                                      recentsStore: stickerStore, downloader: StubDownloader(data: still))
        #expect(sticker.art == .sticker)
        sticker.updateQuery("herz")
        await warte { sticker.state == .results([item]) }
        #expect(sticker.state == .results([item]))
        var datei: URL?
        let ok = await sticker.send(item) { url in
            datei = url
            return true
        }
        #expect(ok)
        #expect(datei?.pathExtension == "gif")
        #expect(stickerStore.ids() == ["herz"])
        // The same still picture is not a GIF.
        let gif = GifBrowserModel(apiKey: "key", service: FakeGifService(), recentsStore: MemoryRecentGifStore(),
                                  downloader: StubDownloader(data: still))
        #expect(await gif.send(item) { _ in true } == false)
        #expect(gif.sendError == GifSendError.notAnimatedImage.message)
        #expect(GifArt.sticker.recentSchluessel != GifArt.gif.recentSchluessel)
    }

    @Test @MainActor func aFailedSendRemembersNothing() async throws {
        let data = animatedGIFData()
        let store = MemoryRecentGifStore()
        let model = GifBrowserModel(apiKey: "key", service: FakeGifService(), recentsStore: store,
                                    downloader: StubDownloader(data: data))
        await model.opened()
        let ok = await model.send(gifItem(id: "verloren", renditions: [rendition(.fixedHeight, size: data.count)])) { _ in false }
        #expect(!ok)
        #expect(store.ids().isEmpty)
        #expect(model.sendError != nil)
    }

    @Test @MainActor func aDownloadProblemIsSaidInThePicker() async {
        let model = GifBrowserModel(apiKey: "key", service: FakeGifService(), recentsStore: MemoryRecentGifStore(),
                                    downloader: StubDownloader(failure: .tooLarge(3_000_000)))
        await model.opened()
        let ok = await model.send(gifItem(renditions: [rendition(.fixedHeight, size: 1_000)])) { _ in true }
        #expect(!ok)
        #expect(model.sendError == GifSendError.tooLarge(3_000_000).message)
    }

    @Test @MainActor func theRecentStoreKeepsOnlyIds() {
        let store = MemoryRecentGifStore(["a", "b"])
        store.add("c")
        store.add("a")
        #expect(store.ids().prefix(3) == ["a", "c", "b"])
        #expect(!store.ids().contains { $0.contains("http") })
    }
}

extension FakeGifService {
    func setFailure(_ error: GifServiceError?) { failure = error }
}
