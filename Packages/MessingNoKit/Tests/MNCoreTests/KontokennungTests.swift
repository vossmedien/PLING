import Foundation
import Testing
@testable import MNCore

/// The account's own number or name belongs under a service only while two accounts need telling apart.
@Suite struct KontokennungTests {
    @Test func oneAccountNeedsNoIdentification() {
        #expect(!Kontokennung.zeigen(anzahl: 0))
        #expect(!Kontokennung.zeigen(anzahl: 1))
        #expect(Kontokennung.zeigen(anzahl: 2))
        #expect(Kontokennung.zeigen(anzahl: 5))
    }

    @Test func aNumberIsTheLastChoice() {
        // The user's own name wins.
        #expect(Kontokennung.bevorzugt(eigener: "Privat", dienst: "+49 162 2838535", ersatz: "491622838535") == "Privat")
        // A workspace/profile name beats the phone number.
        #expect(Kontokennung.bevorzugt(eigener: nil, dienst: "Arbeit", ersatz: "491622838535") == "Arbeit")
        #expect(Kontokennung.bevorzugt(eigener: nil, dienst: "vossmedien.slack.com", ersatz: "T01-U1") == "vossmedien.slack.com")
        // Only a number left: it stays, so the account is still reachable.
        #expect(Kontokennung.bevorzugt(eigener: nil, dienst: "+49 162 2838535", ersatz: "491622838535") == "+49 162 2838535")
        #expect(Kontokennung.bevorzugt(eigener: "  ", dienst: "", ersatz: nil) == nil)
    }

    @Test func aNumberIsRecognisedAsOne() {
        #expect(Kontokennung.istNummer("+49 162 2838535"))
        #expect(Kontokennung.istNummer("491622838535"))
        #expect(Kontokennung.istNummer("(030) 123-45"))
        #expect(!Kontokennung.istNummer("Arbeit"))
        #expect(!Kontokennung.istNummer("vossmedien.slack.com"))
        #expect(!Kontokennung.istNummer(""))
    }
}
