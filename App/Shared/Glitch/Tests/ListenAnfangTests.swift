import CoreGraphics
import XCTest

/// The iPhone list's top rule (issue #63): it follows its top when rows unfold over it, keeps a reader where they read,
/// and does not stay "away from the top" when a finger lifts after the rows unfolded under it.
nonisolated final class ListenAnfangTests: XCTestCase {
    func testAmAnfangOhneFingerFolgtDemNeuenAnfang() {
        // Stood at its top with inset 100; the rows unfolded to 180; UIKit kept the old offset.
        XCTAssertEqual(ListenAnfang.entscheiden(inset: 180, offset: -100, gefuehrt: false, alt: 100),
                       .folgen(anfang: 180))
    }

    func testMitFingerBleibtAmAnfangUndMerktDenAltenAnfang() {
        // Same, but a finger still rests on the list: no jump under the finger, yet not "away from the top".
        XCTAssertEqual(ListenAnfang.entscheiden(inset: 180, offset: -100, gefuehrt: true, alt: 100),
                       .melden(oben: true, anfang: 100))
        // The finger lets go without momentum: the next judgement follows.
        XCTAssertEqual(ListenAnfang.entscheiden(inset: 180, offset: -100, gefuehrt: false, alt: 100),
                       .folgen(anfang: 180))
    }

    func testLeserWeiterUntenWirdNichtWeggerissen() {
        // Reading further down when the inset grows: no follow, reported as away from the top, nothing remembered.
        XCTAssertEqual(ListenAnfang.entscheiden(inset: 180, offset: 400, gefuehrt: false, alt: nil),
                       .melden(oben: false, anfang: nil))
        // Even with a remembered top, a list that has left it is not pulled back.
        XCTAssertEqual(ListenAnfang.entscheiden(inset: 180, offset: 400, gefuehrt: false, alt: 100),
                       .melden(oben: false, anfang: nil))
    }

    func testAmAnfangOhneAenderungMeldetUndMerktDenAnfang() {
        XCTAssertEqual(ListenAnfang.entscheiden(inset: 180, offset: -180, gefuehrt: false, alt: 180),
                       .melden(oben: true, anfang: 180))
        // Pulled beyond the top (bounce) still counts as at the top.
        XCTAssertEqual(ListenAnfang.entscheiden(inset: 180, offset: -240, gefuehrt: true, alt: nil),
                       .melden(oben: true, anfang: 180))
    }

    func testFingerZiehtVomAltenAnfangInDenInhalt() {
        // The rows unfolded under a finger, then the finger scrolls into the content: an ordinary scroll again.
        XCTAssertEqual(ListenAnfang.entscheiden(inset: 180, offset: 60, gefuehrt: true, alt: 100),
                       .melden(oben: false, anfang: nil))
    }
}
