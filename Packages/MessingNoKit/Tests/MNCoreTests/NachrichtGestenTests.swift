import CoreGraphics
import Testing
@testable import MNCore

@Suite struct AntwortWischTests {
    @Test func onlyRightwardHorizontalPullsBecomeAReplySwipe() {
        #expect(AntwortWisch.beginnt(dx: 20, dy: 4))
        // Leftward starts nothing (no second swipe action), vertical stays with scrolling, diagonal with neither.
        #expect(!AntwortWisch.beginnt(dx: -20, dy: 0))
        #expect(!AntwortWisch.beginnt(dx: 4, dy: -30))
        #expect(!AntwortWisch.beginnt(dx: 20, dy: 15))
        #expect(!AntwortWisch.beginnt(dx: 0, dy: 0))
    }

    @Test func aPullFromTheLeftEdgeStaysWithTheBackSwipe() {
        // The system's interactive pop gesture owns the left edge; a touch there never becomes a reply, however far
        // it is dragged to the right afterwards.
        #expect(AntwortWisch.imRandbereich(startX: 0))
        #expect(AntwortWisch.imRandbereich(startX: 4))
        #expect(AntwortWisch.imRandbereich(startX: AntwortWisch.randzone - 0.5))
        #expect(!AntwortWisch.imRandbereich(startX: AntwortWisch.randzone))
        #expect(!AntwortWisch.imRandbereich(startX: 22))
        #expect(!AntwortWisch.imRandbereich(startX: 120))
    }

    @Test func offsetFollowsTheFingerUpToTheThresholdThenGivesWayLikeARubberBand() {
        #expect(AntwortWisch.versatz(-30) == 0)
        #expect(AntwortWisch.versatz(30) == 30)
        #expect(AntwortWisch.versatz(AntwortWisch.schwelle) == AntwortWisch.schwelle)
        let weit = AntwortWisch.versatz(400)
        #expect(weit > AntwortWisch.schwelle)
        #expect(weit < AntwortWisch.anschlag)
        #expect(AntwortWisch.versatz(120) < AntwortWisch.versatz(200))
    }

    @Test func ownBubblesOnlyMoveIntoTheRoomUpToTheScreenEdge() {
        // An own bubble ends at the screen's edge already; it uses the inset and never runs past it.
        #expect(AntwortWisch.eigenerVersatz(0, freiraum: 12) == 0)
        #expect(AntwortWisch.eigenerVersatz(8, freiraum: 12) == 8)
        #expect(AntwortWisch.eigenerVersatz(40, freiraum: 12) == 12)
        #expect(AntwortWisch.eigenerVersatz(72, freiraum: 12) == 12)
        #expect(AntwortWisch.eigenerVersatz(40, freiraum: 0) == 0)
        #expect(AntwortWisch.eigenerVersatz(-5, freiraum: 12) == 0)
        // The arrow still fills up to the threshold from the whole pull, not from the capped offset.
        #expect(AntwortWisch.fortschritt(40) == 40.0 / AntwortWisch.schwelle)
    }

    @Test func releaseStartsTheReplyOnlyFromTheThreshold() {
        #expect(!AntwortWisch.ausgeloest(AntwortWisch.versatz(40)))
        #expect(AntwortWisch.ausgeloest(AntwortWisch.versatz(56)))
        #expect(AntwortWisch.ausgeloest(AntwortWisch.versatz(300)))
        #expect(AntwortWisch.fortschritt(AntwortWisch.versatz(28)) == 0.5)
        #expect(AntwortWisch.fortschritt(AntwortWisch.versatz(300)) == 1)
    }

    @Test func hapticTickFiresOnceWhenCrossingOutward() {
        #expect(AntwortWisch.ueberschreitet(vorher: 50, jetzt: 57))
        #expect(!AntwortWisch.ueberschreitet(vorher: 57, jetzt: 70))
        #expect(!AntwortWisch.ueberschreitet(vorher: 70, jetzt: 50))
    }
}

@Suite struct NachrichtOverlayLayoutTests {
    private let bereich = CGRect(x: 0, y: 0, width: 390, height: 760)
    private let leiste = CGSize(width: 290, height: 44)
    private let menue = CGSize(width: 230, height: 220)

    @Test func middleMessageStaysWhereItIsWithBarAboveAndMenuBelow() {
        let blase = CGRect(x: 12, y: 300, width: 220, height: 60)
        let lage = NachrichtOverlayLayout.platziere(blase: blase, bereich: bereich, leiste: leiste, menue: menue, eigen: false)
        #expect(lage.blase == blase)
        #expect(!lage.gekuerzt)
        #expect(lage.leiste.maxY == blase.minY - NachrichtOverlayLayout.abstand)
        #expect(lage.menue.minY == blase.maxY + NachrichtOverlayLayout.abstand)
        #expect(lage.leiste.minX == NachrichtOverlayLayout.rand)
    }

    @Test func messageAtTheTopMovesDownUntilTheBarFits() {
        let blase = CGRect(x: 12, y: 10, width: 220, height: 60)
        let lage = NachrichtOverlayLayout.platziere(blase: blase, bereich: bereich, leiste: leiste, menue: menue, eigen: false)
        #expect(lage.leiste.minY == NachrichtOverlayLayout.rand)
        #expect(lage.blase.minY > blase.minY)
    }

    @Test func messageAtTheBottomMovesUpUntilTheMenuFits() {
        let blase = CGRect(x: 150, y: 700, width: 228, height: 50)
        let lage = NachrichtOverlayLayout.platziere(blase: blase, bereich: bereich, leiste: leiste, menue: menue, eigen: true)
        #expect(lage.menue.maxY == bereich.maxY - NachrichtOverlayLayout.rand)
        #expect(lage.blase.maxY < blase.maxY)
        // Own messages align bar and menu to the bubble's trailing edge, inside the screen.
        #expect(lage.menue.maxX == blase.maxX)
        #expect(lage.leiste.maxX <= bereich.maxX - NachrichtOverlayLayout.rand)
    }

    @Test func longMessageIsCutToTheRoomLeftAndEverythingStaysInside() {
        let blase = CGRect(x: 12, y: -400, width: 300, height: 1400)
        let lage = NachrichtOverlayLayout.platziere(blase: blase, bereich: bereich, leiste: leiste, menue: menue, eigen: false)
        #expect(lage.gekuerzt)
        #expect(lage.leiste.minY >= bereich.minY + NachrichtOverlayLayout.rand)
        #expect(lage.menue.maxY <= bereich.maxY - NachrichtOverlayLayout.rand + 0.001)
        #expect(lage.blase.height < blase.height)
    }

    /// Large accessibility text: a menu taller than the room keeps bar, a strip of the message and the menu on screen;
    /// the menu frame is capped (the view scrolls it). Before, this case put the bar at y = -56.
    @Test func tallMenuIsCappedSoTheBarStaysOnScreen() {
        let flach = CGRect(x: 0, y: 0, width: 390, height: 600)
        let blase = CGRect(x: 12, y: 280, width: 220, height: 44)
        let lage = NachrichtOverlayLayout.platziere(blase: blase, bereich: flach, leiste: CGSize(width: 223, height: 34),
                                                    menue: CGSize(width: 232, height: 550), eigen: false)
        #expect(lage.leiste.minY >= flach.minY + NachrichtOverlayLayout.rand)
        #expect(lage.menue.maxY <= flach.maxY - NachrichtOverlayLayout.rand + 0.001)
        #expect(lage.menue.height < 550)
        #expect(lage.blase.height >= NachrichtOverlayLayout.mindestBlase)
    }
}
