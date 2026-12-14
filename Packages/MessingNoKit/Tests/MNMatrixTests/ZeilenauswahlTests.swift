import Foundation
import Testing
@testable import MNMatrix

/// Enters a row the way the view does: the pointer arrives, the bar follows at the machine's own deadline.
private func betritt(_ auswahl: inout Zeilenauswahl, _ zeile: String, bei jetzt: TimeInterval = 0) {
    auswahl.zeigerBetritt(zeile, jetzt: jetzt)
    auswahl.takt(jetzt + auswahl.zeit.ersteVerzoegerung)
}

@Suite struct ZeilenauswahlTests {
    @Test func hoverZeigtGenauDieEineZeile() {
        var auswahl = Zeilenauswahl()
        betritt(&auswahl, "a")
        #expect(auswahl.aktiv == "a")
    }

    @Test func derNaechsteHoverLoestDenVorherigenAb() {
        var auswahl = Zeilenauswahl()
        betritt(&auswahl, "a")
        betritt(&auswahl, "b", bei: 1)
        #expect(auswahl.aktiv == "b")
    }

    @Test func einSpaetesVerlassenLoeschtDieNeueZeileNicht() {
        // Fast pointer movement: the delayed leave of the old row may arrive after the new row took over.
        var auswahl = Zeilenauswahl()
        betritt(&auswahl, "a")
        betritt(&auswahl, "b", bei: 1)
        auswahl.zeigerVerlaesst("a", jetzt: 1.2)
        auswahl.takt(2)
        #expect(auswahl.aktiv == "b")
    }

    // MARK: - Verzögerung, Nachbar und Gnadenzeit

    @Test func dieErsteLeisteWartet350Millisekunden() {
        var auswahl = Zeilenauswahl()
        auswahl.zeigerBetritt("a", jetzt: 0)
        auswahl.takt(0.34)
        #expect(auswahl.aktiv == nil)
        #expect(auswahl.naechsteFrist == 0.35)
        auswahl.takt(0.35)
        #expect(auswahl.aktiv == "a")
    }

    @Test func eineZeileOhneWartezeitBeimNachbarn() {
        // A bar is already out: the neighbour opens immediately instead of waiting another 350 ms.
        var auswahl = Zeilenauswahl()
        betritt(&auswahl, "a")
        auswahl.zeigerBetritt("b", jetzt: 0.4)
        #expect(auswahl.aktiv == "b")
        #expect(auswahl.naechsteFrist == nil)
    }

    @Test func verlassenHaeltDieLeisteFuerDieGnadenzeit() {
        var auswahl = Zeilenauswahl()
        betritt(&auswahl, "a")
        auswahl.zeigerVerlaesst("a", jetzt: 0.5)
        auswahl.takt(0.5 + auswahl.zeit.gnadenzeit - 0.01)
        #expect(auswahl.aktiv == "a")
        auswahl.takt(0.5 + auswahl.zeit.gnadenzeit)
        #expect(auswahl.aktiv == nil)
    }

    @Test func zurueckInDerGnadenzeitZeigtDieLeisteSofort() {
        // Moving from the bubble onto the bar (or back) must not restart the 350 ms.
        var auswahl = Zeilenauswahl()
        betritt(&auswahl, "a")
        auswahl.zeigerVerlaesst("a", jetzt: 0.5)
        auswahl.leisteZeigen("a", jetzt: 0.55)
        #expect(auswahl.aktiv == "a")
        auswahl.takt(10)
        #expect(auswahl.aktiv == "a")
    }

    // MARK: - H1: Bubble → Leiste → Bubble

    @Test func zurueckVonDerLeisteAufDieEigeneBubbleHaeltSie() {
        // The bar sits inside the row. Moving from the bar back onto the bubble sends no new enter, so a leave of
        // the bar must not schedule the 180 ms grace while the row still holds the pointer.
        var auswahl = Zeilenauswahl()
        betritt(&auswahl, "a")
        auswahl.leisteZeigen("a", jetzt: 1)
        auswahl.leisteVerlaesst("a", jetzt: 1.2)
        #expect(auswahl.verbergenAb == nil)
        auswahl.takt(100)
        #expect(auswahl.aktiv == "a")
    }

    @Test func dieZeileVorDerLeisteVerliertDieLeisteNicht() {
        // SwiftUI may deliver "row still inside" before "bar left"; that order must not hide either.
        var auswahl = Zeilenauswahl()
        betritt(&auswahl, "a")
        auswahl.zeigerBetritt("a", jetzt: 1)
        auswahl.leisteZeigen("a", jetzt: 1.1)
        auswahl.leisteVerlaesst("a", jetzt: 1.2)
        auswahl.takt(100)
        #expect(auswahl.aktiv == "a")
    }

    @Test func dieLeisteVerlaesstMitDerZeileHaeltDieGnade() {
        // A real leave (bar and row gone) still gets its grace and then disappears.
        var auswahl = Zeilenauswahl()
        betritt(&auswahl, "a")
        auswahl.leisteZeigen("a", jetzt: 1)
        auswahl.zeigerVerlaesst("a", jetzt: 1.1)
        auswahl.leisteVerlaesst("a", jetzt: 1.2)
        auswahl.takt(1.2 + auswahl.zeit.gnadenzeit - 0.01)
        #expect(auswahl.aktiv == "a")
        auswahl.takt(1.2 + auswahl.zeit.gnadenzeit)
        #expect(auswahl.aktiv == nil)
        #expect(auswahl.leisteUnterZeiger == nil)
    }

    @Test func scrollenNimmtDieMausLeisteZurueckUndPlantNichts() {
        var auswahl = Zeilenauswahl()
        auswahl.zeigerBetritt("a", jetzt: 0)
        auswahl.takt(0.4)
        auswahl.gescrollt()
        #expect(auswahl.aktiv == nil)
        #expect(auswahl.naechsteFrist == nil)
        // A row sliding under a resting pointer must not build a bar after the fact.
        auswahl.takt(5)
        #expect(auswahl.aktiv == nil)
    }

    @Test func scrollenLaesstDenTastaturfokusStehen() {
        var auswahl = Zeilenauswahl()
        auswahl.fokusSetzen("a")
        auswahl.gescrollt()
        #expect(auswahl.aktiv == "a")
    }

    @Test func zweiZeilenSindNieGleichzeitigAktiv() {
        var auswahl = Zeilenauswahl()
        betritt(&auswahl, "a")
        auswahl.zeigerBetritt("b", jetzt: 0.5)
        #expect(auswahl.aktiv == "b")
        auswahl.leisteZeigen("a", jetzt: 0.6)
        #expect(auswahl.aktiv == "a")
        #expect(auswahl.hover == "a")
    }

    // MARK: - Tastatur

    @Test func tastaturfokusZeigtDieZeileOhneMaus() {
        var auswahl = Zeilenauswahl()
        auswahl.fokusSetzen("a")
        #expect(auswahl.aktiv == "a")
    }

    @Test func einKlickFokusUnterDemZeigerHaeltDieLeisteNicht() {
        // Clicking a row focuses it, but the pointer already shows its bar; after leaving no bar may stay.
        var auswahl = Zeilenauswahl()
        auswahl.zeigerBetritt("a", jetzt: 0)
        auswahl.fokusSetzen("a")
        auswahl.zeigerVerlaesst("a", jetzt: 0.1)
        auswahl.takt(1)
        #expect(auswahl.aktiv == nil)
    }

    @Test func hoverSchlaegtFokusUndGibtIhnWiederZurueck() {
        var auswahl = Zeilenauswahl()
        auswahl.fokusSetzen("a")
        betritt(&auswahl, "b")
        #expect(auswahl.aktiv == "b")
        auswahl.zeigerVerlaesst("b", jetzt: 0.5)
        auswahl.takt(1)
        #expect(auswahl.aktiv == "a")
    }

    @Test func fokuswechselZeigtNurDieNeueZeile() {
        var auswahl = Zeilenauswahl()
        auswahl.fokusSetzen("a")
        auswahl.fokusSetzen("b")
        auswahl.fokusVerlieren("a")
        #expect(auswahl.aktiv == "b")
    }

    @Test func einSpaetesFokusverlierenLoeschtDenNeuenFokusNicht() {
        var auswahl = Zeilenauswahl()
        auswahl.fokusSetzen("a")
        auswahl.fokusSetzen("b")
        auswahl.fokusVerlieren("a")
        #expect(auswahl.aktiv == "b")
    }

    @Test func eineEntfernteZeileBehaeltDieLeisteNicht() {
        var auswahl = Zeilenauswahl()
        betritt(&auswahl, "a")
        auswahl.zeileEntfernt("a")
        #expect(auswahl.aktiv == nil)

        auswahl.fokusSetzen("b")
        auswahl.zeileEntfernt("b")
        #expect(auswahl.aktiv == nil)
    }

    /// Review P2: a row removed while its bar holds the pointer must not leave the bar-pointer owner behind.
    @Test func eineEntfernteZeileGibtDieLeisteFrei() {
        var auswahl = Zeilenauswahl()
        betritt(&auswahl, "a")
        auswahl.leisteZeigen("a", jetzt: 1)
        auswahl.zeileEntfernt("a")
        #expect(auswahl.leisteUnterZeiger == nil)
        // Row b can now open and, after a real leave, hide again.
        betritt(&auswahl, "b", bei: 2)
        auswahl.zeigerVerlaesst("b", jetzt: 2.5)
        auswahl.takt(2.5 + auswahl.zeit.gnadenzeit)
        #expect(auswahl.aktiv == nil)
    }

    @Test func entfernteZeilePlantKeineSpaetereLeiste() {
        var auswahl = Zeilenauswahl()
        auswahl.zeigerBetritt("a", jetzt: 0)
        auswahl.zeileEntfernt("a")
        auswahl.takt(1)
        #expect(auswahl.aktiv == nil)
        #expect(auswahl.naechsteFrist == nil)
    }

    /// #29: the corner button reaches into the row above. That row's enter must not take the button away.
    @Test func einKnopfUnterDemZeigerBleibtWennDieNachbarzeileBetretenWird() {
        var auswahl = Zeilenauswahl()
        betritt(&auswahl, "b")
        auswahl.leisteZeigen("b", jetzt: 1)
        auswahl.zeigerBetritt("a", jetzt: 1.1)
        auswahl.zeigerVerlaesst("b", jetzt: 1.1)
        auswahl.takt(1.1 + auswahl.zeit.gnadenzeit)
        #expect(auswahl.aktiv == "b")
    }

    @Test func nachDemKnopfUebernimmtDieZeileUnterDemZeiger() {
        var auswahl = Zeilenauswahl()
        betritt(&auswahl, "b")
        auswahl.leisteZeigen("b", jetzt: 1)
        auswahl.zeigerBetritt("a", jetzt: 1.1)
        auswahl.zeigerVerlaesst("b", jetzt: 1.1)
        auswahl.leisteVerlaesst("b", jetzt: 1.2)
        #expect(auswahl.aktiv == "a")
        #expect(auswahl.naechsteFrist == nil)
    }
}
