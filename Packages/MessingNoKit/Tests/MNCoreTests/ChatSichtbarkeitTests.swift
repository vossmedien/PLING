import Testing
@testable import MNCore

@Suite struct ChatSichtbarkeitTests {
    @Test func letzteZeileKnappUeberDemEingabefeldIstSichtbar() {
        // Exactly the reported state: only the bottom padding and the sentinel lie below the last row.
        #expect(ChatSichtbarkeit.neuesteSichtbar(unten: 12))
        #expect(ChatSichtbarkeit.neuesteSichtbar(unten: 0))
    }

    @Test func hochgescrolltBrauchtDenKnopf() {
        #expect(!ChatSichtbarkeit.neuesteSichtbar(unten: 61))
        #expect(!ChatSichtbarkeit.neuesteSichtbar(unten: 207))
    }

    @Test func dieToleranzDecktRundungUndRahmen() {
        #expect(ChatSichtbarkeit.neuesteSichtbar(unten: 16))
        #expect(!ChatSichtbarkeit.neuesteSichtbar(unten: 16.5))
        #expect(ChatSichtbarkeit.neuesteSichtbar(unten: 20, toleranz: 24))
    }

    @Test func derSprungknopfBlinktNichtWaehrendDerChatMitlaeuft() {
        // Content grew below a following chat: no button.
        #expect(!ChatSichtbarkeit.sprungKnopfZeigen(unten: 400, folgt: true, nutzerRollt: false))
        // The reader is scrolling or has left the end: the button shows.
        #expect(ChatSichtbarkeit.sprungKnopfZeigen(unten: 400, folgt: true, nutzerRollt: true))
        #expect(ChatSichtbarkeit.sprungKnopfZeigen(unten: 400, folgt: false, nutzerRollt: false))
    }

    @Test func einKleinerSchubNachObenZeigtKeinenKnopf() {
        // One pixel or a short nudge up is no reading up (3.11.2026: the button came at once).
        #expect(!ChatSichtbarkeit.sprungKnopfZeigen(unten: 1, folgt: false, nutzerRollt: true))
        #expect(!ChatSichtbarkeit.sprungKnopfZeigen(unten: 120, folgt: false, nutzerRollt: false))
        #expect(ChatSichtbarkeit.sprungKnopfZeigen(unten: 121, folgt: false, nutzerRollt: false))
    }

    @Test func einChatDerDieFlaecheNichtFuelltLaedtAeltereSeitenSelbst() {
        // 7.11.2026: four rows in a 600 pt chat, older messages on the server, nothing to scroll: it stayed so.
        #expect(ChatSichtbarkeit.aelterLaden(nutzerRollt: false, inhalt: 260, sichtbar: 600))
        #expect(ChatSichtbarkeit.aelterLaden(nutzerRollt: false, inhalt: 600, sichtbar: 600))
        // Filled: only the reader's own scroll up pages, so the open does not page through the whole history.
        #expect(!ChatSichtbarkeit.aelterLaden(nutzerRollt: false, inhalt: 601, sichtbar: 600))
        #expect(ChatSichtbarkeit.aelterLaden(nutzerRollt: true, inhalt: 3000, sichtbar: 600))
        // No measurement yet: the open's own first page decides, not an unmeasured view.
        #expect(!ChatSichtbarkeit.aelterLaden(nutzerRollt: false, inhalt: 0, sichtbar: 0))
    }

    @Test func nurEineGescheiterteSeiteHaeltDasSelbstNachladenAn() {
        // Review W1: any error text (a failed send) stopped the self-paging of a short chat for good.
        #expect(ChatSichtbarkeit.sentinelLaedt(nutzerRollt: false, ungefuellt: true, seiteGescheitert: false))
        #expect(!ChatSichtbarkeit.sentinelLaedt(nutzerRollt: false, ungefuellt: true, seiteGescheitert: true),
                "offline nicht endlos neu laden")
        #expect(ChatSichtbarkeit.sentinelLaedt(nutzerRollt: true, ungefuellt: false, seiteGescheitert: true),
                "das eigene Rollen lädt immer")
        #expect(!ChatSichtbarkeit.sentinelLaedt(nutzerRollt: false, ungefuellt: false, seiteGescheitert: false))
    }

    private typealias Lage = ChatFolgen.Lage

    /// Scroll geometries of a 600 pt high chat that stands at its end: offset 2400, content 3000, 12 pt padding below.
    private func amEnde(folgt: Bool = true) -> ChatFolgen {
        var folgen = ChatFolgen(folgt: folgt)
        _ = folgen.lage(Lage(versatz: 2400, inhalt: 3000, unten: 0))
        return folgen
    }

    @Test func hochscrollenOhneScrollphaseBeendetDasMitlaufen() {
        // A classic mouse wheel, the scroller or the keyboard: only the position moves, no gesture is reported.
        var folgen = amEnde()
        let zieht1 = folgen.lage(Lage(versatz: 2370, inhalt: 3000, unten: 30))
        #expect(!zieht1)
        #expect(!folgen.folgt)
        // The next notch, or nothing but a picture loading: the reader has left, nothing pulls.
        let zieht1b = folgen.lage(Lage(versatz: 2370, inhalt: 3060, unten: 90))
        #expect(!zieht1b)
        #expect(!folgen.folgt)
    }

    @Test func eineLayoutkorrekturNachDemSendenBeendetDasMitlaufenNicht() {
        // Two sent pictures become one album: the offset moves up first, the content reports its shrink a sample later.
        var folgen = amEnde()
        let zieht = folgen.lage(Lage(versatz: 2207, inhalt: 3008, unten: 201))
        #expect(!zieht)
        _ = folgen.lage(Lage(versatz: 2207, inhalt: 2796, unten: 0))
        #expect(folgen.folgt)
        // The picture loads afterwards and grows: still followed.
        let ziehtSpaeter = folgen.lage(Lage(versatz: 2207, inhalt: 2900, unten: 104))
        #expect(ziehtSpaeter)
    }

    @Test func inhaltWaechstBeimHochscrollenUndZiehtNichtZurueck() {
        // The reader scrolled up a little; afterwards a picture loads, a row measures its real height, a message
        // arrives. None of it may pull the chat down again (lab 3.11.2026: 105 to 351 pt back).
        var folgen = amEnde()
        _ = folgen.lage(Lage(versatz: 2300, inhalt: 3000, unten: 100))
        let zieht2 = folgen.lage(Lage(versatz: 2300, inhalt: 3180, unten: 280))
        #expect(!zieht2)
        let zieht3 = folgen.lage(Lage(versatz: 2300, inhalt: 3240, unten: 340))
        #expect(!zieht3)
        #expect(!folgen.folgt)
    }

    @Test func gummibandAmEndeBeendetDasMitlaufenNicht() {
        // Pulled past the end, the view springs back: that movement up ends at the end and keeps the follow.
        var folgen = amEnde()
        let zieht4 = folgen.lage(Lage(versatz: 2460, inhalt: 3000, unten: -60))
        #expect(!zieht4)
        let zieht5 = folgen.lage(Lage(versatz: 2400, inhalt: 3000, unten: 0))
        #expect(!zieht5)
        #expect(folgen.folgt)
        // A message arrives right after: the chat follows it.
        let zieht6 = folgen.lage(Lage(versatz: 2400, inhalt: 3070, unten: 70))
        #expect(zieht6)
    }

    @Test func schrumpfenderInhaltObenIstKeineLeserbewegung() {
        // Estimated rows above measure smaller; the scroll view moves the offset up by the same amount.
        var folgen = amEnde()
        _ = folgen.lage(Lage(versatz: 2340, inhalt: 2940, unten: 0))
        #expect(folgen.folgt)
    }

    @Test func wachsenderAnhangNachDemSendenBleibtImBlick() {
        // The jump after sending settles while the second attachment still grows below: the chat follows it.
        var folgen = amEnde(folgt: false)
        folgen.ansEnde()
        let zieht7 = folgen.lage(Lage(versatz: 2400, inhalt: 3200, unten: 200))
        #expect(zieht7)
        let zieht8 = folgen.lage(Lage(versatz: 2600, inhalt: 3260, unten: 60))
        #expect(zieht8)
        let zieht9 = folgen.lage(Lage(versatz: 2660, inhalt: 3260, unten: 0))
        #expect(!zieht9)
        #expect(folgen.folgt)
    }

    @Test func zurueckAmEndeFolgtWieder() {
        var folgen = amEnde()
        _ = folgen.lage(Lage(versatz: 2200, inhalt: 3000, unten: 200))
        _ = folgen.lage(Lage(versatz: 2000, inhalt: 3000, unten: 400))
        #expect(!folgen.folgt)
        // Content shrinking below alone brings nobody back.
        _ = folgen.lage(Lage(versatz: 2000, inhalt: 2600, unten: 0))
        #expect(!folgen.folgt)
        _ = folgen.lage(Lage(versatz: 1900, inhalt: 2600, unten: 100))
        // The reader scrolls down to the end again.
        _ = folgen.lage(Lage(versatz: 2000, inhalt: 2600, unten: 0))
        #expect(folgen.folgt)
    }

    @Test func aeltereSeitenBeimHochscrollenZiehenNieNachUnten() {
        var folgen = amEnde()
        _ = folgen.lage(Lage(versatz: 300, inhalt: 3000, unten: 2100))
        // An older page lands above; the scroll view keeps the visible rows by moving the offset down.
        let zieht10 = folgen.lage(Lage(versatz: 2700, inhalt: 5400, unten: 2100))
        #expect(!zieht10)
        #expect(!folgen.folgt)
    }

    @Test func eineAeltereSeiteImSelbenSchrittWieDasHochscrollenZiehtNicht() {
        // The reader flings to the top of a short chat and the older page lands in the same geometry: the offset grew.
        var folgen = amEnde()
        folgen.aeltereSeite(unten: 2100)
        let zieht = folgen.lage(Lage(versatz: 2700, inhalt: 5400, unten: 2100))
        #expect(!zieht)
        #expect(!folgen.folgt)
        // At the very end (a chat shorter than its window) loading older rows changes nothing.
        var kurz = amEnde()
        kurz.aeltereSeite(unten: 0)
        #expect(kurz.folgt)
    }

    @Test func eineGeoeffneteLesemarkeBleibtBeiDerLeserin() {
        // Opened at the marker, the newest message lies below: nothing follows until the reader goes there.
        var folgen = ChatFolgen(folgt: false)
        let zieht11 = folgen.lage(Lage(versatz: 800, inhalt: 3000, unten: 1600))
        #expect(!zieht11)
        let zieht12 = folgen.lage(Lage(versatz: 800, inhalt: 3100, unten: 1700))
        #expect(!zieht12)
        #expect(!folgen.folgt)
    }

    @Test func nachwachsenderInhaltBeimOeffnenStartetKeinMitlaufen() {
        // Before the marker jump the scroll view keeps its bottom anchor and moves down by exactly the rows that
        // arrive. That is no reader coming back to the end (lab 3.11.2026: it started the follow at the marker).
        var folgen = ChatFolgen(folgt: false)
        _ = folgen.lage(Lage(versatz: 0, inhalt: 600, unten: 0))
        _ = folgen.lage(Lage(versatz: 2400, inhalt: 3000, unten: 0))
        #expect(!folgen.folgt)
    }
    @Test func amEndeOhneMitlaufenFolgtDerNaechstenNachricht() {
        // Opened at the marker with everything in sight, or the way down ended on a row measurement: the reader stands
        // at the end without the follow. A message arriving below must still come into view (3.11.2026).
        var folgen = ChatFolgen(folgt: false)
        _ = folgen.lage(Lage(versatz: 2400, inhalt: 3000, unten: 4))
        let zieht = folgen.lage(Lage(versatz: 2400, inhalt: 3070, unten: 74))
        #expect(zieht)
        #expect(folgen.folgt)
    }

    @Test func knappUeberDemEndeZiehtEineNachrichtNicht() {
        // A reader 40 pt above the end has left it; the arriving message stays below and the button counts it.
        var folgen = ChatFolgen(folgt: false)
        _ = folgen.lage(Lage(versatz: 2360, inhalt: 3000, unten: 40))
        let zieht = folgen.lage(Lage(versatz: 2360, inhalt: 3070, unten: 110))
        #expect(!zieht)
        #expect(!folgen.folgt)
    }
}
