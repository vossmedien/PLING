import CoreGraphics
import Testing
@testable import MNCore

@Suite struct RailOrdnerMasseTests {
    @Test func containedTileIsSmallerThanAStandaloneTile() {
        #expect(RailOrdnerMasse.kachelMac < 44)
        #expect(RailOrdnerMasse.kachelIPhone < 44)
        #expect(RailOrdnerMasse.kachelMac >= 28)
        #expect(RailOrdnerMasse.kachelIPhone >= 28)
    }

    @Test func iPhoneHitAreaKeepsThePlatformMinimum() {
        // Apple's iPhone minimum is 44 pt; the Mac row is checked in the app's Glitch tests (Theme).
        #expect(RailOrdnerMasse.trefferIPhone >= 44)
        #expect(RailOrdnerMasse.trefferIPhone >= RailOrdnerMasse.kachelIPhone)
    }

    @Test func massesAreWholePixels() {
        let werte = [RailOrdnerMasse.kachelMac, RailOrdnerMasse.kachelIPhone,
                     RailOrdnerMasse.trefferIPhone, RailOrdnerMasse.klammerBreite]
        for wert in werte { #expect(wert == wert.rounded()) }
    }
}
