import Foundation
import Testing
@testable import MNMatrix

@Suite struct LaborAnmeldungRegelTests {
    @Test func eineFrischeInstallationDarfAnmelden() {
        #expect(LaborAnmeldungRegel.darfErsetzen(signedOut: true, gespeicherterServer: nil))
        #expect(LaborAnmeldungRegel.darfErsetzen(signedOut: true, gespeicherterServer: "https://messingno.example"))
    }

    @Test func eineEchteSitzungBleibtAuchMitLoopbackZielStehen() {
        // The review case: MN_DEBUG_SERVER is loopback, but the stored session is the real account.
        #expect(!LaborAnmeldungRegel.darfErsetzen(signedOut: false, gespeicherterServer: "https://messingno.example"))
        #expect(!LaborAnmeldungRegel.darfErsetzen(signedOut: false, gespeicherterServer: nil))
    }

    @Test func eineLaborSitzungDarfErsetztWerden() {
        #expect(LaborAnmeldungRegel.darfErsetzen(signedOut: false, gespeicherterServer: "http://127.0.0.1:28018"))
        #expect(LaborAnmeldungRegel.darfErsetzen(signedOut: false, gespeicherterServer: "http://localhost:18448"))
        #expect(LaborAnmeldungRegel.darfErsetzen(signedOut: false, gespeicherterServer: "http://[::1]:8008"))
    }

    /// Review N2: the DEBUG Siri lab driver acts only for the lab login on loopback.
    @Test func laborTreiberNurMitLaborkonto() {
        #expect(LaborAnmeldungRegel.istLaborkonto(laborAktiv: true, gespeicherterServer: "http://127.0.0.1:18036"))
        #expect(!LaborAnmeldungRegel.istLaborkonto(laborAktiv: true, gespeicherterServer: "https://messingno.example"))
        #expect(!LaborAnmeldungRegel.istLaborkonto(laborAktiv: true, gespeicherterServer: nil))
        #expect(!LaborAnmeldungRegel.istLaborkonto(laborAktiv: false, gespeicherterServer: "http://127.0.0.1:18036"))
    }

    @Test func loopbackWirdErkannt() {
        #expect(LaborAnmeldungRegel.istLoopback("http://127.0.0.1:18448"))
        #expect(LaborAnmeldungRegel.istLoopback("http://localhost:28018"))
        #expect(!LaborAnmeldungRegel.istLoopback("https://messingno.46.225.219.193.sslip.io"))
    }
}
