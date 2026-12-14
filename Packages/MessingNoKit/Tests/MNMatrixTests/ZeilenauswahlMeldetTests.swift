import Foundation
import Observation
import Testing
@testable import MNMatrix

/// The row selection of an open chat notifies its readers only when it changed. Every row that scrolls out of the
/// timeline reports to it and every row on screen reads it; before 13.11.2026 each such report re-ran all rows.
@MainActor @Suite struct ZeilenauswahlMeldetTests {
    private func gespraech() -> ConversationModel {
        ConversationModel(labRoomID: "!labor:labor", summary: nil, rows: [])
    }

    /// Runs `aendern` and says whether a reader of the selection was notified by it.
    private func gemeldet(_ gespraech: ConversationModel, _ aendern: () -> Void) -> Bool {
        final class Marke: @unchecked Sendable { var gesetzt = false }
        let marke = Marke()
        withObservationTracking { _ = gespraech.zeilenauswahl.aktiv } onChange: { marke.gesetzt = true }
        aendern()
        return marke.gesetzt
    }

    @Test func aRowThatLeavesWithoutABarNotifiesNobody() {
        let offen = gespraech()
        #expect(!gemeldet(offen) { offen.zeilenauswahl.zeileEntfernt("zeile-1") })
        #expect(!gemeldet(offen) { offen.zeilenauswahl.gescrollt() })
    }

    @Test func aChangedSelectionStillNotifies() {
        let offen = gespraech()
        #expect(gemeldet(offen) { offen.zeilenauswahl.fokusSetzen("zeile-1") })
        #expect(offen.zeilenauswahl.aktiv == "zeile-1")
        // The row with the bar leaves: the bar goes, and that is a change.
        #expect(gemeldet(offen) { offen.zeilenauswahl.zeileEntfernt("zeile-1") })
        #expect(offen.zeilenauswahl.aktiv == nil)
    }
}
