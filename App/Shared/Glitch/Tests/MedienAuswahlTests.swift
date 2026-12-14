import Foundation
import MNCore
import XCTest

/// The shared selection: what a tap opens, where paging goes and what closing leaves behind. One code path
/// for chat, gallery and status feed on both platforms.
nonisolated final class MedienAuswahlTests: XCTestCase {
    @MainActor
    private func posten(_ id: String, _ name: String) -> MedienPosten {
        MedienPosten(id: id, name: name, art: MedienArt.aus(name: name), groesse: nil,
                     laden: { .daten(Data()) })
    }

    @MainActor
    func testOpeningPutsTheTappedItemInFront() {
        let auswahl = MedienAuswahl()
        let liste = [posten("a", "a.png"), posten("b", "b.png"), posten("c", "c.gif")]
        auswahl.oeffnen(liste, bei: "b")
        XCTAssertTrue(auswahl.istOffen)
        XCTAssertEqual(auswahl.aktuell?.id, "b")
        XCTAssertEqual(auswahl.bilder.map(\.id), ["a", "b", "c"], "alle Medien des Chats blättern mit")
        XCTAssertTrue(auswahl.istBildersammlung)
    }

    /// The gallery pages through every medium, not only pictures; at the end it stops instead of wrapping.
    @MainActor
    func testPagingGoesThroughAllMediaWithoutWrapping() {
        let auswahl = MedienAuswahl()
        auswahl.oeffnen([posten("a", "a.png"), posten("v", "v.mp4"), posten("b", "b.png")], bei: "a")
        XCTAssertEqual(auswahl.bilder.map(\.id), ["a", "v", "b"])
        auswahl.weiter()
        XCTAssertEqual(auswahl.aktuell?.id, "v")
        auswahl.weiter()
        XCTAssertEqual(auswahl.aktuell?.id, "b")
        auswahl.weiter()
        XCTAssertEqual(auswahl.aktuell?.id, "b", "am letzten Medium bleibt der Betrachter stehen")
        auswahl.zurueck()
        XCTAssertEqual(auswahl.aktuell?.id, "v")
    }

    @MainActor
    func testASingleMediumDoesNotPage() {
        let auswahl = MedienAuswahl()
        auswahl.oeffnen([posten("a", "a.png")], bei: "a")
        XCTAssertFalse(auswahl.istBildersammlung)
        auswahl.weiter()
        XCTAssertEqual(auswahl.aktuell?.id, "a")

        // A video and a picture in one chat are one gallery; the video is not skipped.
        auswahl.oeffnen([posten("v", "v.mp4"), posten("b", "b.png")], bei: "v")
        XCTAssertTrue(auswahl.istBildersammlung)
        auswahl.weiter()
        XCTAssertEqual(auswahl.aktuell?.id, "b")
    }

    @MainActor
    func testBackwardsAtTheFirstLoadedMediumStaysPutWithoutAChat() {
        let auswahl = MedienAuswahl()
        auswahl.oeffnen([posten("a", "a.png"), posten("b", "b.png")], bei: "a")
        auswahl.zurueck()
        XCTAssertEqual(auswahl.aktuell?.id, "a", "ohne Chat gibt es keine ältere Seite zum Nachladen")
    }

    @MainActor
    func testAnUnknownIdStillOpensTheFirstAvailable() {
        let auswahl = MedienAuswahl()
        auswahl.oeffnen([posten("a", "a.png"), posten("b", "b.png")], bei: "fehlt")
        XCTAssertEqual(auswahl.aktuell?.id, "a")
    }

    @MainActor
    func testClosingLeavesNothingOpen() {
        let auswahl = MedienAuswahl()
        auswahl.oeffnen([posten("a", "a.png")], bei: "a")
        auswahl.schliessen()
        XCTAssertFalse(auswahl.istOffen)
        XCTAssertNil(auswahl.aktuell)
        XCTAssertEqual(auswahl.index, 0)
    }

    /// Gallery and chat present the viewer from their own sheet; two selections must not share a state.
    @MainActor
    func testGalleryAndChatDoNotShareTheirViewer() {
        let chat = MedienAuswahl()
        let galerie = MedienAuswahl()
        chat.oeffnen([posten("a", "a.png")], bei: "a")
        XCTAssertTrue(chat.istOffen)
        XCTAssertFalse(galerie.istOffen, "die Galerie öffnet nichts mit")
        galerie.oeffnen([posten("b", "b.png")], bei: "b")
        XCTAssertEqual(chat.aktuell?.id, "a")
        XCTAssertEqual(galerie.aktuell?.id, "b")
        galerie.schliessen()
        XCTAssertTrue(chat.istOffen, "das Schließen der Galerie lässt den Chat-Betrachter offen")
        XCTAssertFalse(galerie.istOffen)
    }
}
