import MNMatrix
import SwiftUI
import XCTest

/// SwiftUI's scroll phases as `LeserGeste` reads them (review N1, 3.11.2026): `.tracking` is a touch that has not
/// scrolled, so it may never count as the reader taking a chat over from its pending jump.
nonisolated final class LeserGesteTests: XCTestCase {
    @MainActor func testTrackingIstNurEineBeruehrung() {
        XCTAssertEqual(LeserGeste.Phase(ScrollPhase.tracking), .beruehrt)
        XCTAssertEqual(LeserGeste.Phase(ScrollPhase.interacting), .bewegt)
        XCTAssertEqual(LeserGeste.Phase(ScrollPhase.decelerating), .gleitet)
        XCTAssertEqual(LeserGeste.Phase(ScrollPhase.animating), .animiert)
        XCTAssertEqual(LeserGeste.Phase(ScrollPhase.idle), .ruhe)
    }

    @MainActor func testTippenUndLoslassenUebernimmtNicht() {
        var geste = LeserGeste()
        XCTAssertFalse(geste.phase(LeserGeste.Phase(ScrollPhase.tracking), oben: 4_000, unten: 0))
        XCTAssertFalse(geste.phase(LeserGeste.Phase(ScrollPhase.idle), oben: 4_000, unten: 0))
    }
}
