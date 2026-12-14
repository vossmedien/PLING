import Foundation
import Testing
@testable import MNMatrix

@Suite struct FokusZeitleisteTests {
    private let jetzt = Date(timeIntervalSince1970: 1_000_000)

    @Test func eineGeladeneNachrichtBleibtImLiveVerlauf() {
        // The notification's message is the newest one: the chat must keep receiving (3.11.2026).
        #expect(FokusZeitleiste.schritt(enthalten: true, ereignisZeit: nil, neuesteZeit: nil, amAnfang: false,
                                        seiten: 0) == .live)
    }

    @Test func eineNochNichtSynchronisierteNachrichtKommtLive() {
        // A push opened the app before the sync delivered the message: it is newer than the loaded window.
        #expect(FokusZeitleiste.schritt(enthalten: false, ereignisZeit: jetzt, neuesteZeit: jetzt.addingTimeInterval(-600),
                                        amAnfang: false, seiten: 0) == .live)
    }

    @Test func einImportMitAltenZeitenLaesstDieNachrichtErreichbar() {
        // Review 3.11.2026: a bridge import appended messages with old original times, so the loaded window's oldest
        // time lay before the message. It counted as „on its way“ and was never paged to nor opened in a window.
        // The old rule compared with that oldest time (-90 000 s); the newest loaded one (`jetzt`) is what counts.
        let ziel = jetzt.addingTimeInterval(-3_600)
        #expect(FokusZeitleiste.schritt(enthalten: false, ereignisZeit: ziel, neuesteZeit: jetzt, amAnfang: false,
                                        seiten: 0) == .weiterBlaettern)
        #expect(FokusZeitleiste.schritt(enthalten: false, ereignisZeit: ziel, neuesteZeit: jetzt, amAnfang: false,
                                        seiten: FokusZeitleiste.seiten) == .fokussiert)
    }

    @Test func gleichAltWieDasNeuesteIstNichtUnterwegs() {
        #expect(FokusZeitleiste.schritt(enthalten: false, ereignisZeit: jetzt, neuesteZeit: jetzt, amAnfang: true,
                                        seiten: 0) == .fokussiert)
    }

    @Test func eineAeltereNachrichtBlaettertErstImLiveVerlauf() {
        #expect(FokusZeitleiste.schritt(enthalten: false, ereignisZeit: jetzt.addingTimeInterval(-9_000),
                                        neuesteZeit: jetzt, amAnfang: false, seiten: 0) == .weiterBlaettern)
        #expect(FokusZeitleiste.schritt(enthalten: false, ereignisZeit: jetzt.addingTimeInterval(-9_000),
                                        neuesteZeit: jetzt, amAnfang: false, seiten: 1) == .weiterBlaettern)
    }

    @Test func eineSehrAlteNachrichtOeffnetDasFensterUmSie() {
        // A search hit from last year: beyond the pages searched, so the detached window shows its context.
        #expect(FokusZeitleiste.schritt(enthalten: false, ereignisZeit: jetzt.addingTimeInterval(-9_000),
                                        neuesteZeit: jetzt, amAnfang: false, seiten: FokusZeitleiste.seiten) == .fokussiert)
        #expect(FokusZeitleiste.schritt(enthalten: false, ereignisZeit: jetzt.addingTimeInterval(-9_000),
                                        neuesteZeit: jetzt, amAnfang: true, seiten: 0) == .fokussiert)
    }

    @Test func ohneBekannteZeitBleibtDerLiveChat() {
        // Offline or an unknown event: the live chat is better than a window that might not open.
        #expect(FokusZeitleiste.schritt(enthalten: false, ereignisZeit: nil, neuesteZeit: jetzt, amAnfang: false,
                                        seiten: FokusZeitleiste.seiten) == .live)
    }
}

/// When an open chat may send its read receipt: never for what the reader could not have seen.
@Suite struct LesebestaetigungTests {
    @Test func amSichtbarenEndeOhneFokusGehtSieRaus() {
        #expect(Lesebestaetigung.erlaubt(stumm: false, fenster: false, sprungAusstehend: false, endeSichtbar: true))
        #expect(!Lesebestaetigung.erlaubt(stumm: false, fenster: false, sprungAusstehend: false, endeSichtbar: false))
    }

    @Test func vorDemSprungZurNachrichtGehtKeineRaus() {
        // Review 3.11.2026: opened at an older message, the view stood at the end while older pages loaded, and the
        // receipt for the room's newest message went out before the jump.
        #expect(!Lesebestaetigung.erlaubt(stumm: false, fenster: false, sprungAusstehend: true, endeSichtbar: true))
    }

    @Test func imLosgeloestenFensterGehtNieEineRaus() {
        #expect(!Lesebestaetigung.erlaubt(stumm: false, fenster: true, sprungAusstehend: false, endeSichtbar: true))
        #expect(!Lesebestaetigung.erlaubt(stumm: false, fenster: true, sprungAusstehend: true, endeSichtbar: true))
    }

    @Test func derSprungDesAssistentenBleibtStumm() {
        #expect(!Lesebestaetigung.erlaubt(stumm: true, fenster: false, sprungAusstehend: false, endeSichtbar: true))
    }
}

/// Review N1 (3.11.2026): a tap during the loading of a chat opened at one message released its read receipt.
@Suite struct LeserGesteTests {
    @Test func einTippenGibtNichtsFrei() {
        var geste = LeserGeste()
        _ = geste.phase(.beruehrt, oben: 4_000, unten: 0)
        let frei = geste.phase(.ruhe, oben: 4_000, unten: 0)
        #expect(!frei)
    }

    @Test func eineBeruehrungOhneBewegungGibtNichtsFrei() {
        // Mac: a trackpad or wheel touch may report `.interacting` before the content moved.
        var geste = LeserGeste()
        _ = geste.phase(.bewegt, oben: 4_000, unten: 0)
        let frei = geste.phase(.ruhe, oben: 4_001, unten: 0)
        #expect(!frei)
    }

    @Test func eineSeiteDarueberWaehrendDesTippensIstKeineBewegung() {
        // The list keeps its end (bottom anchor) while 900 pt of older rows load above: only the top distance grows.
        var amEnde = LeserGeste()
        _ = amEnde.phase(.beruehrt, oben: 4_000, unten: 0)
        let frei = amEnde.phase(.ruhe, oben: 4_900, unten: 0)
        #expect(!frei)
        // A view that leaves its offset alone: only the bottom distance grows.
        var oben = LeserGeste()
        _ = oben.phase(.beruehrt, oben: 4_000, unten: 0)
        let freiOben = oben.phase(.ruhe, oben: 4_000, unten: 900)
        #expect(!freiOben)
    }

    @Test func echtesScrollenGibtFrei() {
        var geste = LeserGeste()
        _ = geste.phase(.beruehrt, oben: 4_000, unten: 0)
        _ = geste.phase(.bewegt, oben: 4_000, unten: 0)
        let frei = geste.phase(.gleitet, oben: 3_820, unten: 180)
        #expect(frei)
        // Judged once: the rest after the fling is no second takeover.
        let nochmal = geste.phase(.ruhe, oben: 3_700, unten: 300)
        #expect(!nochmal)
    }

    @Test func einGummibandAmEndeGibtFrei() {
        // On the device the release reports `.decelerating` while the area still stands 40 pt past the end (the
        // bottom distance is negative there). It releases, which is harmless: the reader pulled at the visible end.
        var geste = LeserGeste()
        _ = geste.phase(.beruehrt, oben: 4_000, unten: 0)
        _ = geste.phase(.bewegt, oben: 4_000, unten: 0)
        let frei = geste.phase(.gleitet, oben: 4_040, unten: -40)
        #expect(frei)
    }

    @Test func einBeruehrenOhneBewegungAmEndeFedertNichtsFrei() {
        // A touch at the end that never pulls: the area did not move, nothing is released.
        var geste = LeserGeste()
        _ = geste.phase(.bewegt, oben: 4_000, unten: 0)
        let frei = geste.phase(.ruhe, oben: 4_000, unten: 0)
        #expect(!frei)
    }

    @Test func derSprungDerAppIstKeineGeste() {
        var geste = LeserGeste()
        _ = geste.phase(.animiert, oben: 4_000, unten: 0)
        let frei = geste.phase(.ruhe, oben: 600, unten: 3_400)
        #expect(!frei)
    }
}
