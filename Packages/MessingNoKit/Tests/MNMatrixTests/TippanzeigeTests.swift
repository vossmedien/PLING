import Foundation
import Testing
@testable import MNMatrix

@Suite struct TippanzeigeTests {
    @Test func niemandTipptZeigtNichts() {
        #expect(Tippanzeige.text(anzahl: 0) == nil)
        #expect(Tippanzeige.text(anzahl: -1) == nil)
    }

    @Test func einePersonImEinzelchatOhneNamen() {
        #expect(Tippanzeige.text(anzahl: 1) == "tippt…")
        #expect(Tippanzeige.text(anzahl: 1, name: nil) == "tippt…")
    }

    @Test func einePersonInDerGruppeMitNamen() {
        #expect(Tippanzeige.text(anzahl: 1, name: "Mira") == "Mira tippt…")
    }

    @Test func mehrerePersonenWerdenGezaehlt() {
        #expect(Tippanzeige.text(anzahl: 2, name: "Mira") == "2 Personen tippen…")
        #expect(Tippanzeige.text(anzahl: 7) == "7 Personen tippen…")
    }

    @Test func dieListeSagtKurzTippt() {
        #expect(Tippanzeige.liste == "tippt…")
    }

    @Test func einTippenOhneStoppLaeuftAb() {
        #expect(Tippanzeige.ablauf == 10)
    }
}
