import QuartzCore
import XCTest

nonisolated final class EntschluesselungsBildfolgeTests: XCTestCase {
    private func bild() throws -> CGImage {
        let kontext = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try XCTUnwrap(kontext.makeImage())
    }

    /// A normal bubble runs at 20 Hz: the longest run (0.7 s) is 14 steps, the shortest (0.3 s) 6.
    func testNormaleBlaseLaeuftImZwanzigstelTakt() {
        let groesse = CGSize(width: 225, height: 17)
        XCTAssertEqual(EntschluesselungsBildfolge.schritte(dauer: 0.7, groesse: groesse, skala: 2), 14)
        XCTAssertEqual(EntschluesselungsBildfolge.schritte(dauer: 0.3, groesse: groesse, skala: 2), 6)
        XCTAssertEqual(EntschluesselungsBildfolge.schritte(dauer: 0.01, groesse: groesse, skala: 2), 1)
    }

    /// All bitmaps of one run (steps + 1) stay inside the budget; a text too large for two bitmaps gets no run.
    func testBildBudgetKuerztUndSchaltetBeiRiesentextAb() {
        let budget = EntschluesselungsBildfolge.bildBudget
        // 1000 × 600 pt at 2x is 9.6 MB per bitmap: two fit into 24 MB, so one step.
        let gross = CGSize(width: 1000, height: 600)
        let schritte = EntschluesselungsBildfolge.schritte(dauer: 0.7, groesse: gross, skala: 2)
        XCTAssertEqual(schritte, 1)
        XCTAssertLessThanOrEqual((schritte + 1) * 2000 * 1200 * 4, budget)
        // 600 × 500 pt at 2x is 4.8 MB: five bitmaps, four steps instead of fourteen.
        XCTAssertEqual(EntschluesselungsBildfolge.schritte(dauer: 0.7, groesse: CGSize(width: 600, height: 500), skala: 2), 4)
        // A 40,000 character message (about 600 × 16,000 pt, 76 MB as one bitmap): nothing is drawn.
        XCTAssertEqual(EntschluesselungsBildfolge.schritte(dauer: 0.7, groesse: CGSize(width: 600, height: 16000), skala: 2), 0)
        XCTAssertEqual(EntschluesselungsBildfolge.schritte(dauer: 0.7, groesse: CGSize(width: 1000, height: 1600), skala: 2), 0)
    }

    /// The run plays on the render server: discrete keys, one more key time than values (without it Core Animation
    /// ignores the animation), the real text only at the very end, removed when done.
    func testAnimationIstDiskretUndEndetAufDemLetztenBild() throws {
        let bilder = try (0 ..< 5).map { _ in try bild() }
        let animation = EntschluesselungsBildfolge.animation(bilder, dauer: 0.7)
        XCTAssertEqual(animation.keyPath, "contents")
        XCTAssertEqual(animation.calculationMode, .discrete)
        XCTAssertEqual(animation.values?.count, 5)
        let zeiten = try XCTUnwrap(animation.keyTimes?.map(\.doubleValue))
        XCTAssertEqual(zeiten, [0, 0.25, 0.5, 0.75, 1, 1])
        XCTAssertEqual(animation.duration, 0.7, accuracy: 0.0001)
        XCTAssertEqual(animation.repeatCount, 0)
        XCTAssertTrue(animation.isRemovedOnCompletion)
    }

    func testZweiBilderSindEinSchritt() throws {
        let animation = EntschluesselungsBildfolge.animation([try bild(), try bild()], dauer: 0.3)
        XCTAssertEqual(animation.keyTimes?.map(\.doubleValue), [0, 1, 1])
    }
}
