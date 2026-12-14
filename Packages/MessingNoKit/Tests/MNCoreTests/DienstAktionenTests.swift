import Foundation
import Testing
@testable import MNCore

/// What a tile offers and what one removal choice touches — one rule, every combination.
@Suite struct DienstAktionenTests {
    @Test func aNativeOnlyTileOffersChatAndTheWebLogin() {
        let angebot = DienstAktionenRegel.angebot(hatNativ: true, hatWeb: false,
                                                  hatBridge: true, hatWebAdresse: true)
        #expect(angebot == [.chat, .webAnmelden, .entfernen])
    }

    @Test func aWebOnlyTileOffersWebAndTheNativeLogin() {
        let angebot = DienstAktionenRegel.angebot(hatNativ: false, hatWeb: true,
                                                  hatBridge: true, hatWebAdresse: true)
        #expect(angebot == [.web, .nativVerbinden, .entfernen])
    }

    @Test func aTileWithBothSidesOffersBothViews() {
        let angebot = DienstAktionenRegel.angebot(hatNativ: true, hatWeb: true,
                                                  hatBridge: true, hatWebAdresse: true)
        #expect(angebot == [.chat, .web, .entfernen])
    }

    @Test func aServiceWithoutBridgeOrAddressOffersNoAddEntry() {
        let angebot = DienstAktionenRegel.angebot(hatNativ: false, hatWeb: true,
                                                  hatBridge: false, hatWebAdresse: false)
        #expect(angebot == [.web, .entfernen])
    }

    @Test func aTileWithNoRemovableSideOffersNoRemoveEntry() {
        // The login-less remainder of a service with named logins: its "native side" is not an account of its own.
        let angebot = DienstAktionenRegel.angebot(hatNativ: true, hatWeb: false,
                                                  hatBridge: true, hatWebAdresse: true, entfernbar: false)
        #expect(angebot == [.chat, .webAnmelden])
        #expect(!angebot.contains(.entfernen))
    }

    @Test func removingBothSidesIsOnlyOfferedWhenBothExist() {
        #expect(DienstEntfernenRegel.seiten(hatNativ: true, hatWeb: true) == [.web, .nativ, .beides])
        #expect(DienstEntfernenRegel.seiten(hatNativ: true, hatWeb: false) == [.nativ])
        #expect(DienstEntfernenRegel.seiten(hatNativ: false, hatWeb: true) == [.web])
        #expect(DienstEntfernenRegel.seiten(hatNativ: false, hatWeb: false).isEmpty)
    }

    @Test func eachChoiceTouchesExactlyItsSide() {
        #expect(DienstEntfernenRegel.betrifft(.web) == (web: true, nativ: false))
        #expect(DienstEntfernenRegel.betrifft(.nativ) == (web: false, nativ: true))
        #expect(DienstEntfernenRegel.betrifft(.beides) == (web: true, nativ: true))
    }
}
