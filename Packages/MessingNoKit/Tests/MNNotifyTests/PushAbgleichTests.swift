import Foundation
import Testing
@testable import MNNotify

/// #80: push and app arrive together. Invented rooms and events only.
@Suite struct PushAbgleichTests {
    private let nachricht = PushAbgleich.Nachricht(raum: "!labor:hs", ereignis: "$neu")
    private let vorher = Date(timeIntervalSince1970: 1_000)

    @Test func aMessagePushNamesRoomAndEvent() {
        #expect(PushAbgleich.nachricht(["room_id": "!labor:hs", "event_id": "$neu", "unread_count": 2]) == nachricht)
    }

    @Test func aCountOnlyPushOrAHalfOneNamesNoMessage() {
        #expect(PushAbgleich.nachricht(["unread_count": 0]) == nil)
        #expect(PushAbgleich.nachricht(["room_id": "!labor:hs"]) == nil)
        #expect(PushAbgleich.nachricht(["event_id": "$neu"]) == nil)
        #expect(PushAbgleich.nachricht(["room_id": "", "event_id": "$neu"]) == nil)
    }

    // Measured on build 1904: the open chat had shown and read the message 0.42 s before the push, the banner came anyway.
    @Test func inFrontTheOpenChatShowsNoBanner() {
        #expect(!PushAbgleich.imVordergrundZeigen(nachricht, offenerChatSichtbar: true, raum: nil))
    }

    @Test func inFrontAReadRoomWithExactlyThisEventShowsNoBanner() {
        let gelesen = PushAbgleich.Raumstand(neuestesEreignis: "$neu", zeit: vorher, ungelesen: 0)
        #expect(!PushAbgleich.imVordergrundZeigen(nachricht, offenerChatSichtbar: false, raum: gelesen))
    }

    @Test func inFrontAPushFasterThanTheSyncStillShows() {
        // The list still shows the room read at its older message: not proof that the new one was seen.
        let alt = PushAbgleich.Raumstand(neuestesEreignis: "$alt", zeit: vorher, ungelesen: 0)
        #expect(PushAbgleich.imVordergrundZeigen(nachricht, offenerChatSichtbar: false, raum: alt))
        let unbekannt = PushAbgleich.Raumstand(neuestesEreignis: nil, zeit: vorher, ungelesen: 0)
        #expect(PushAbgleich.imVordergrundZeigen(nachricht, offenerChatSichtbar: false, raum: unbekannt))
    }

    @Test func inFrontAnUnreadMessageOrAnUnknownRoomShows() {
        let ungelesen = PushAbgleich.Raumstand(neuestesEreignis: "$neu", zeit: vorher, ungelesen: 1)
        #expect(PushAbgleich.imVordergrundZeigen(nachricht, offenerChatSichtbar: false, raum: ungelesen))
        #expect(PushAbgleich.imVordergrundZeigen(nachricht, offenerChatSichtbar: false, raum: nil))
    }

    @Test func theBackgroundSyncIsDoneWhenTheRoomNamesTheEvent() {
        let alt = PushAbgleich.Raumstand(neuestesEreignis: "$alt", zeit: vorher, ungelesen: 0)
        let neu = PushAbgleich.Raumstand(neuestesEreignis: "$neu", zeit: vorher, ungelesen: 1)
        #expect(PushAbgleich.fertig(nachricht, vorher: alt, jetzt: neu))
    }

    @Test func theBackgroundSyncIsDoneWhenTheRoomHasAYoungerMessage() {
        // The look-up that names the event may fail in the background; the room's time moving on is enough.
        let alt = PushAbgleich.Raumstand(neuestesEreignis: nil, zeit: vorher, ungelesen: 0)
        let neu = PushAbgleich.Raumstand(neuestesEreignis: nil, zeit: vorher.addingTimeInterval(5), ungelesen: 1)
        #expect(PushAbgleich.fertig(nachricht, vorher: alt, jetzt: neu))
    }

    @Test func theBackgroundSyncWaitsWhileTheRoomIsUnchanged() {
        let alt = PushAbgleich.Raumstand(neuestesEreignis: "$alt", zeit: vorher, ungelesen: 0)
        #expect(!PushAbgleich.fertig(nachricht, vorher: alt, jetzt: alt))
        #expect(!PushAbgleich.fertig(nachricht, vorher: alt, jetzt: nil))
        let ohneZeit = PushAbgleich.Raumstand(neuestesEreignis: nil, zeit: nil, ungelesen: 0)
        #expect(!PushAbgleich.fertig(nachricht, vorher: nil, jetzt: ohneZeit))
    }

    @Test func aRoomTheListDidNotKnowIsDoneOnceItHasAMessage() {
        let neu = PushAbgleich.Raumstand(neuestesEreignis: nil, zeit: vorher, ungelesen: 1)
        #expect(PushAbgleich.fertig(nachricht, vorher: nil, jetzt: neu))
    }

    @Test func theBudgetLeavesRoomForTheStopInsideTheSystemsWindow() {
        // iOS grants about 30 s for a content-available wake; sync wait plus the moment after must stay well below.
        #expect(PushAbgleich.frist(fensterOffen: false) + PushAbgleich.nachlauf <= .seconds(15))
    }

    @Test func aPushInsideAnOpenWindowWaitsLess() {
        // Review #80: the running sync often has the second message before its push; the room then never looks newer.
        #expect(PushAbgleich.frist(fensterOffen: true) < PushAbgleich.frist(fensterOffen: false))
        #expect(PushAbgleich.frist(fensterOffen: true) >= .seconds(2))
    }

    @MainActor @Test func overlappingPushesStartTheSyncOnceAndStopItAfterTheLast() async {
        let fenster = PushAbgleichFenster()
        var gestoppt = 0
        #expect(await fenster.beginne())
        #expect(await !fenster.beginne())
        await fenster.beende { gestoppt += 1 }
        #expect(gestoppt == 0)
        await fenster.beende { gestoppt += 1 }
        #expect(gestoppt == 1)
        #expect(fenster.offen == 0)
    }

    @MainActor @Test func aPushThatBeginsDuringTheStopWaitsForIt() async {
        let fenster = PushAbgleichFenster()
        var schritte: [String] = []
        _ = await fenster.beginne()
        let (stoppLaeuft, freigabe) = AsyncStream<Void>.makeStream()
        let (stoppBegonnen, meldeBeginn) = AsyncStream<Void>.makeStream()
        let ende = Task { @MainActor in
            await fenster.beende {
                schritte.append("stopp-anfang")
                meldeBeginn.yield()
                for await _ in stoppLaeuft { break }
                schritte.append("stopp-ende")
            }
        }
        for await _ in stoppBegonnen { break }
        let zweiter = Task { @MainActor in
            let startet = await fenster.beginne()
            schritte.append("zweiter-beginnt start=\(startet)")
        }
        await Task.yield()
        freigabe.yield()
        await ende.value
        await zweiter.value
        #expect(schritte == ["stopp-anfang", "stopp-ende", "zweiter-beginnt start=true"])
    }
}
