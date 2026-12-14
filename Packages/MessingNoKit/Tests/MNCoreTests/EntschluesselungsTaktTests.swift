import Foundation
import Testing
@testable import MNCore

@Suite struct EntschluesselungsTaktTests {
    @Test func kurzeNachrichtBleibtImUnterenBereich() {
        #expect(EntschluesselungsTakt.millisekunden(zeichen: 1) == 300)
        #expect(EntschluesselungsTakt.millisekunden(zeichen: 2) == 300)
        #expect(EntschluesselungsTakt.millisekunden(zeichen: 0) == 300)
    }

    @Test func langeNachrichtIstGedeckelt() {
        #expect(EntschluesselungsTakt.millisekunden(zeichen: 20) == 440)
        #expect(EntschluesselungsTakt.millisekunden(zeichen: 100) == 700)
        #expect(EntschluesselungsTakt.millisekunden(zeichen: 10_000) == 700)
        #expect(EntschluesselungsTakt.dauer(zeichen: 40) == .milliseconds(700))
    }

    @Test func aufdeckungLaeuftVonNullBisGanzUndNieZurueck() {
        var vorher = 0
        for schritt in 0...20 {
            let sichtbar = EntschluesselungsTakt.sichtbar(zeichen: 12, anteil: Double(schritt) / 20)
            #expect(sichtbar >= vorher)
            #expect(sichtbar >= 0 && sichtbar <= 12)
            vorher = sichtbar
        }
        #expect(EntschluesselungsTakt.sichtbar(zeichen: 12, anteil: 0) == 0)
        #expect(EntschluesselungsTakt.sichtbar(zeichen: 12, anteil: 1) == 12)
        #expect(EntschluesselungsTakt.sichtbar(zeichen: 0, anteil: 0.5) == 0)
    }

    @Test func nurNeueFremdeNachrichtenUndNichtsGegenRuhe() {
        #expect(EntschluesselungsTakt.aktiv(neu: true, eigen: false, reduziert: false, ruhig: false))
        #expect(!EntschluesselungsTakt.aktiv(neu: true, eigen: true, reduziert: false, ruhig: false))
        #expect(!EntschluesselungsTakt.aktiv(neu: true, eigen: false, reduziert: true, ruhig: false))
        #expect(!EntschluesselungsTakt.aktiv(neu: true, eigen: false, reduziert: false, ruhig: true))
        #expect(!EntschluesselungsTakt.aktiv(neu: false, eigen: false, reduziert: false, ruhig: false))
    }
}
