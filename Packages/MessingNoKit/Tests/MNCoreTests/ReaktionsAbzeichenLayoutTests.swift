import CoreGraphics
import Testing
@testable import MNCore

@Suite struct ReaktionsAbzeichenLayoutTests {
    @Test func ueberlappungUndUeberhangStimmen() {
        // A 24 pt badge with a 3 pt overlap hangs 21 pt below the edge; its top sits 3 pt inside.
        let hoehe: CGFloat = 24
        #expect(ReaktionsAbzeichenLayout.versatzY(gesamtHoehe: hoehe) == 21)
        #expect(ReaktionsAbzeichenLayout.ueberhang(gesamtHoehe: hoehe) == 21)
    }

    @Test func iphoneTrefferflaecheErreicht44Punkte() {
        // Visible 24 + 20 hit room = 44 pt target.
        #expect(24 + ReaktionsAbzeichenLayout.trefferUntenIPhone >= 44)
    }

    @Test func bodenAbstandDecktDenUeberhang() {
        // Mac: no invisible hit room.
        let mac = ReaktionsAbzeichenLayout.bodenAbstand(trefferUnten: 0)
        #expect(mac >= ReaktionsAbzeichenLayout.ueberhang(gesamtHoehe: 24))
        // iPhone: visible 24 + 20 hit room.
        let iphone = ReaktionsAbzeichenLayout.bodenAbstand(trefferUnten: ReaktionsAbzeichenLayout.trefferUntenIPhone)
        #expect(iphone >= ReaktionsAbzeichenLayout.ueberhang(gesamtHoehe: 44))
        #expect(iphone > mac)
    }

    @Test func eineZuKleineZeileFaelltAuf() {
        #expect(!ReaktionsAbzeichenLayout.passtInBoden(gesamtHoehe: 44, bodenAbstand: 12))
        #expect(ReaktionsAbzeichenLayout.passtInBoden(gesamtHoehe: 44,
                                                      bodenAbstand: ReaktionsAbzeichenLayout.bodenAbstand(trefferUnten: 20)))
    }
}
