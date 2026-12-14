import MNCore
import SwiftUI
import XCTest

/// The Mac rail's real hit area is the whole row (68 × 58 pt). The smaller contained tile must not shrink it:
/// this test fails if the rail row or the rail width drops below the Mac minimum of 28 pt.
nonisolated final class OrdnerTrefferTests: XCTestCase {
    @MainActor func testRailRowKeepsTheMacMinimumForContainedTiles() {
        XCTAssertGreaterThanOrEqual(Theme.railRowHeight, 28)
        XCTAssertGreaterThanOrEqual(Theme.railWidth, 28)
        XCTAssertLessThan(RailOrdnerMasse.kachelMac, Theme.tileSize)
        XCTAssertLessThanOrEqual(RailOrdnerMasse.kachelMac, Theme.railWidth)
    }
}
