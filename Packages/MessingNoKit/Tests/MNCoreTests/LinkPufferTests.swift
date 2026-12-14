import Testing
@testable import MNCore

/// `messingno://ask` may send a question: every link must run exactly once, also when the window is reopened.
@Suite struct LinkPufferTests {
    @Test func einStartlinkWartetBisZumFensterUndLaeuftEinmal() {
        var puffer = LinkPuffer<String>()
        #expect(puffer.ankommen(["ask-1"]).isEmpty)
        #expect(puffer.verbinden() == ["ask-1"])
        #expect(puffer.verbinden().isEmpty)
    }

    @Test func mitFensterGehtJederLinkDirektDurch() {
        var puffer = LinkPuffer<String>()
        _ = puffer.verbinden()
        #expect(puffer.ankommen(["ask-1"]) == ["ask-1"])
        #expect(puffer.ankommen(["share-1"]) == ["share-1"])
        // Reopening the window replays nothing that already ran.
        puffer.trennen()
        #expect(puffer.verbinden().isEmpty)
    }

    @Test func geschlossenesFensterPuffertNurDieNeuenLinks() {
        var puffer = LinkPuffer<String>()
        _ = puffer.verbinden()
        #expect(puffer.ankommen(["ask-1"]) == ["ask-1"])
        puffer.trennen()
        #expect(puffer.ankommen(["ask-2"]).isEmpty)
        #expect(puffer.verbinden() == ["ask-2"])
        #expect(puffer.ankommen(["ask-3"]) == ["ask-3"])
    }

    @Test func trennenOhneVerbindenBleibtBeiNull() {
        var puffer = LinkPuffer<String>()
        puffer.trennen()
        #expect(puffer.ankommen(["ask-1"]).isEmpty)
        #expect(puffer.verbinden() == ["ask-1"])
    }
}
