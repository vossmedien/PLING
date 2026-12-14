import Foundation
import Testing
@testable import MNGif

/// The picker tile must animate, so its preview is the smallest animated rendition GIPHY offers — never the large
/// `fixed_width` file the old parser used for every tile.
@Suite struct GifPreviewChoiceTests {
    /// The parser stores the chosen preview in `previewURL`; these tests exercise the choice itself, so the stored
    /// value stays empty.
    private func item(_ renditions: [GifRendition]) -> GifItem {
        GifItem(id: "x", title: "", rating: "pg-13", previewURL: nil, renditions: renditions)
    }

    @Test func theSmallestAnimationWins() {
        let item = item([
            rendition(.fixedWidth, size: 3_000_000),
            rendition(.fixedHeight, size: 2_000_000),
            rendition(.fixedWidthSmall, size: 120_000),
            rendition(.fixedHeightSmall, size: 90_000),
        ])
        #expect(GifPreviewChoice.url(for: item) == item.renditions.first { $0.kind == .fixedWidthSmall }?.url)
    }

    @Test func giphysOwnSmallPreviewIsAFallback() {
        let item = item([
            rendition(.fixedWidth, size: 3_000_000),
            rendition(.previewGif, size: 40_000),
        ])
        #expect(GifPreviewChoice.url(for: item) == item.renditions.first { $0.kind == .previewGif }?.url)
    }

    @Test func aResponseWithoutSmallRenditionsKeepsTheOldWidth() {
        let item = item([rendition(.fixedWidth, size: 2_500_000)])
        #expect(GifPreviewChoice.url(for: item) == item.renditions.first?.url)
    }

    @Test func theStoredPreviewURLIsUsedFirst() {
        let stored = URL(string: "https://media.giphy.com/media/x/200w.gif")!
        let item = GifItem(id: "x", title: "", rating: "pg-13", previewURL: stored,
                           renditions: [rendition(.fixedWidthSmall, size: 1)])
        #expect(GifPreviewChoice.url(for: item) == stored)
    }

    @Test func noRenditionAndNoStoredURLIsNil() {
        #expect(GifPreviewChoice.url(for: gifItem()) == nil)
    }

    /// The send path must not start sending GIPHY's tiny preview just because the picker now prefers it.
    @Test func sendingStillStartsWithTheChatRendition() {
        let item = gifItem(renditions: [
            rendition(.previewGif, size: 10_000),
            rendition(.fixedWidthSmall, size: 80_000),
            rendition(.fixedHeight, size: 400_000),
        ])
        #expect(GifRenditionChoice.choose(from: item)?.kind == .fixedHeight)
    }
}
