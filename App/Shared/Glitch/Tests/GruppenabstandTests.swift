import MNMatrix
import XCTest

/// A row with its own layout (an album) keeps the same group spacing as a single message.
nonisolated final class GruppenabstandTests: XCTestCase {
    private func gruppe(beginnt: Bool) -> Nachrichtengruppe {
        Nachrichtengruppe(beginnt: beginnt, endet: true, zeigtAbsender: beginnt, zeigtAvatar: beginnt, istSystem: false)
    }

    @MainActor func testAlbumAmGruppenanfangBekommtDenGruppenabstand() {
        let rand = NachrichtenDarstellung.zeilenrand(fuer: gruppe(beginnt: true))
        XCTAssertEqual(rand.oben, NachrichtenDarstellung.abstandZwischenGruppen)
        XCTAssertGreaterThan(rand.oben, NachrichtenDarstellung.abstandInGruppe)
    }

    @MainActor func testAlbumInDerGruppeBleibtNah() {
        let rand = NachrichtenDarstellung.zeilenrand(fuer: gruppe(beginnt: false))
        XCTAssertEqual(rand.oben, NachrichtenDarstellung.abstandInGruppe)
    }

    @MainActor func testAlbumUndEinzelnachrichtTeilenDenRand() {
        for beginnt in [true, false] {
            for reaktionen in [true, false] {
                let g = gruppe(beginnt: beginnt)
                let rand = NachrichtenDarstellung.zeilenrand(fuer: g, reaktionen: reaktionen)
                XCTAssertEqual(rand.oben, NachrichtenDarstellung.oben(fuer: g))
                XCTAssertEqual(rand.unten, NachrichtenDarstellung.unten(fuer: g, reaktionen: reaktionen))
            }
        }
    }
}
