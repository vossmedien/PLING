import Foundation
import MNCore
import Testing
@testable import MNMatrix

private func nachricht(_ id: String, eigen: Bool = false, bei sekunden: TimeInterval = 0,
                       transaktion: String? = nil) -> TimelineRow {
    .message(ChatMessage(id: id, eventID: transaktion == nil ? id : nil, transactionID: transaktion,
                         senderID: eigen ? "@ich:hs" : "@anna:hs",
                         senderName: eigen ? "Ich" : "Anna", body: "Text", kind: .text,
                         timestamp: Date(timeIntervalSince1970: sekunden), isOwn: eigen))
}

@Suite struct NeueNachrichtenRegelTests {
    @Test func angehaengteFremdeNachrichtIstNeu() {
        let vorher = [nachricht("a"), nachricht("b")].map(\.id)
        let jetzt = [nachricht("a"), nachricht("b"), nachricht("c")]
        #expect(NeueNachrichtenRegel.eingetroffen(vorher: vorher, jetzt: jetzt) == ["c"])
    }

    @Test func mehrereNeueWerdenAlleGemeldet() {
        let vorher = [nachricht("a")].map(\.id)
        let jetzt = [nachricht("a"), nachricht("b"), nachricht("c")]
        #expect(NeueNachrichtenRegel.eingetroffen(vorher: vorher, jetzt: jetzt) == ["b", "c"])
    }

    @Test func derErsteAufbauIstKeineAnkunft() {
        // Opening a chat loads its history: nothing may dissolve into glyphs.
        let jetzt = [nachricht("a"), nachricht("b"), nachricht("c")]
        #expect(NeueNachrichtenRegel.eingetroffen(vorher: [], jetzt: jetzt).isEmpty)
    }

    @Test func einAelteresBlattIstKeineAnkunft() {
        let vorher = [nachricht("c"), nachricht("d")].map(\.id)
        let jetzt = [nachricht("a", bei: -120), nachricht("b", bei: -60), nachricht("c"), nachricht("d")]
        #expect(NeueNachrichtenRegel.eingetroffen(vorher: vorher, jetzt: jetzt).isEmpty)
    }

    @Test func einAelteresBlattMitGleicherSekundeIstKeineAnkunft() {
        // Bridge timestamps are second-precise: an older page can carry the same second as the oldest row on screen.
        // The page sits above it, so position decides, not the timestamp alone.
        let vorher = [nachricht("c"), nachricht("d")].map(\.id)
        let jetzt = [nachricht("a"), nachricht("b"), nachricht("c"), nachricht("d")]
        #expect(NeueNachrichtenRegel.eingetroffen(vorher: vorher, jetzt: jetzt).isEmpty)
    }

    @Test func eineLiveNachrichtMitGleicherSekundeGiltAlsAnkunft() {
        // Delivered after "b", although its network time is a moment older: that is a live delivery, not an older page.
        let vorher = [nachricht("a"), nachricht("b", bei: 5)].map(\.id)
        let jetzt = [nachricht("a"), nachricht("b", bei: 5), nachricht("neu")]
        #expect(NeueNachrichtenRegel.eingetroffen(vorher: vorher, jetzt: jetzt) == ["neu"])
    }

    @Test func aeltereSeiteNebenFrueheremBackfillGiltNichtAlsAnkunft() {
        // Review B4: delivered [alt (backfilled, Tue 23:00), c (Wed 09:05)], then the older page [a, b] is inserted at
        // the start of the delivery order. b (11:40) lies between alt (10:00) and c (15:00) in time, so the display
        // puts it between them, inside the arrival window: only the delivery position proves that b is history.
        let vorher = ["alt", "c"]
        let jetzt = [nachricht("a", bei: 0), nachricht("b", bei: 700), nachricht("alt", bei: 600),
                     nachricht("c", bei: 900)]
        #expect(NeueNachrichtenRegel.eingetroffen(vorher: vorher, jetzt: jetzt).isEmpty)
    }

    @Test func eigeneNachrichtBautSichNichtAuf() {
        let vorher = [nachricht("a")].map(\.id)
        let jetzt = [nachricht("a"), nachricht("b", eigen: true)]
        #expect(NeueNachrichtenRegel.eingetroffen(vorher: vorher, jetzt: jetzt).isEmpty)
    }

    @Test func einNeuAufgebauterGleicherStandIstKeineAnkunft() {
        let vorher = [nachricht("a"), nachricht("b")].map(\.id)
        let jetzt = [nachricht("a"), nachricht("b")]
        #expect(NeueNachrichtenRegel.eingetroffen(vorher: vorher, jetzt: jetzt).isEmpty)
    }

    @Test func eineVerschwundeneLetzteZeileMeldetNichts() {
        let vorher = [nachricht("a"), nachricht("b")].map(\.id)
        let jetzt = [nachricht("a"), nachricht("c")]
        #expect(NeueNachrichtenRegel.eingetroffen(vorher: vorher, jetzt: jetzt).isEmpty)
    }
}

/// The shared end rule of an open chat (Mac and iPhone): follow at the end, count and hide away from it.
@Suite struct ChatEndeTests {
    private typealias Lage = ChatFolgen.Lage

    /// Incoming messages after `marke` in `rows`, the way `Zeilenbild.neueNachrichten(ab:)` counts them.
    private func zaehler(_ rows: [TimelineRow]) -> (String?) -> Int {
        { marke in
            guard let marke, let index = rows.firstIndex(where: { $0.id == marke }) else { return 0 }
            return rows[(index + 1)...].filter { if case .message(let m) = $0 { !m.isOwn } else { false } }.count
        }
    }

    /// A chat that opened at its end: 600 pt window, standing at the newest row "b".
    private func amEnde() -> ChatEnde {
        var ende = ChatEnde()
        ende.ansEnde()
        _ = ende.lage(Lage(versatz: 2400, inhalt: 3000, unten: 0), neueste: "b")
        return ende
    }

    @Test func amEndeZiehtEineEingehendeNachrichtInsBild() {
        var ende = amEnde()
        let rows = [nachricht("a"), nachricht("b"), nachricht("c")]
        let schritt1 = ende.zeilen(neuesteVorher: "b", jetzt: rows)
        #expect(!schritt1)
        // The new row grows the content below: the chat is pulled to its end and no button shows.
        let schritt2 = ende.lage(Lage(versatz: 2400, inhalt: 3070, unten: 70), neueste: "c")
        #expect(schritt2)
        #expect(!ende.knopfZeigen(unten: 70, nutzerRollt: false))
        let schritt3 = ende.lage(Lage(versatz: 2470, inhalt: 3070, unten: 0), neueste: "c")
        #expect(!schritt3)
        #expect(ende.neue(zaehler(rows)) == 0)
    }

    @Test func amEndeOhneMitlaufenZiehtEbenfalls() {
        // Opened at the marker with everything in sight: the follow was off, the reader still sees the end.
        var ende = ChatEnde()
        ende.loslassen()
        _ = ende.lage(Lage(versatz: 2400, inhalt: 3000, unten: 0), neueste: "b")
        let schritt4 = ende.lage(Lage(versatz: 2400, inhalt: 3070, unten: 70), neueste: "c")
        #expect(schritt4)
        #expect(ende.folgt)
    }

    @Test func hochgescrolltZaehltUndSpringtNicht() {
        var ende = amEnde()
        _ = ende.lage(Lage(versatz: 1800, inhalt: 3000, unten: 600), neueste: "b")
        var rows = [nachricht("a"), nachricht("b"), nachricht("c")]
        let schritt5 = ende.zeilen(neuesteVorher: "b", jetzt: rows)
        #expect(!schritt5)
        let schritt6 = ende.lage(Lage(versatz: 1800, inhalt: 3070, unten: 670), neueste: "c")
        #expect(!schritt6)
        rows.append(nachricht("d"))
        let schritt7 = ende.lage(Lage(versatz: 1800, inhalt: 3140, unten: 740), neueste: "d")
        #expect(!schritt7)
        #expect(ende.knopfZeigen(unten: 740, nutzerRollt: false))
        #expect(ende.neue(zaehler(rows)) == 2)
    }

    @Test func eigeneNachrichtenZaehlenNichtUndHolenAnsEnde() {
        var ende = amEnde()
        _ = ende.lage(Lage(versatz: 1800, inhalt: 3000, unten: 600), neueste: "b")
        // Sent on this device: the local echo carries the transaction id of the send.
        let rows = [nachricht("a"), nachricht("b"), nachricht("c", eigen: true, transaktion: "t-eigen")]
        #expect(ende.neue(zaehler(rows)) == 0)
        // A message sent here always brings the chat to its end, even from far above.
        let schritt8 = ende.zeilen(neuesteVorher: "b", jetzt: rows)
        #expect(schritt8)
        #expect(ende.folgt)
        #expect(!ende.knopfZeigen(unten: 670, nutzerRollt: false))
    }

    /// Audit S4: an own message from another device (double puppeting, a bridge, the iPhone) has no transaction id
    /// of this device. It must not pull a reader who scrolled far up to the end and lose their position.
    @Test func auditEigeneNachrichtVomAnderenGeraetZiehtNichtAnsEnde() {
        var ende = ChatEnde()
        ende.loslassen()
        _ = ende.lage(Lage(versatz: 0, inhalt: 6000, unten: 5400), neueste: "b")
        let rows = [nachricht("a"), nachricht("b"), nachricht("c", eigen: true)]
        let sprung = ende.zeilen(neuesteVorher: "b", jetzt: rows)
        #expect(!sprung)
        #expect(!ende.folgt)
    }

    /// A message sent on this device still brings the chat to its end: the local echo carries the transaction id.
    @Test func eigeneNachrichtDiesesGeraetsZiehtAnsEnde() {
        var ende = ChatEnde()
        ende.loslassen()
        _ = ende.lage(Lage(versatz: 0, inhalt: 6000, unten: 5400), neueste: "b")
        let rows = [nachricht("a"), nachricht("b"), nachricht("echo", eigen: true, transaktion: "txn-1")]
        let sprung = ende.zeilen(neuesteVorher: "b", jetzt: rows)
        #expect(sprung)
        #expect(ende.folgt)
    }

    /// The SDK keeps a local echo's id when the server confirms it and only the transaction id disappears. The row
    /// stays this device's message; a chat must not treat its own confirmation as a foreign arrival.
    @Test func dasZuvorGeseheneEchoZiehtAuchBestaetigtAnsEnde() {
        var ende = ChatEnde()
        // The echo appeared in a build where another row was newest: recorded, no jump then.
        let lokal = nachricht("echo", eigen: true, transaktion: "txn-1")
        _ = ende.zeilen(neuesteVorher: "a", jetzt: [nachricht("a"), lokal, nachricht("z")])
        ende.loslassen()
        _ = ende.lage(Lage(versatz: 0, inhalt: 6000, unten: 5400), neueste: "z")
        // Confirmed: same row id, no transaction id — and now the newest row.
        let rows = [nachricht("a"), nachricht("z"), nachricht("echo", eigen: true)]
        let sprung = ende.zeilen(neuesteVorher: "z", jetzt: rows)
        #expect(sprung)
        #expect(ende.folgt)
    }

    /// B3: a direct PUT (reused file, „Erneut zustellen“) creates no local echo. The conversation remembers the event id
    /// the server answered; a row arriving with exactly that id was sent on this device and pulls the chat to its end.
    @Test func einDirektversandZiehtUeberSeineEreignisKennungAnsEnde() {
        var ende = ChatEnde()
        ende.loslassen()
        _ = ende.lage(Lage(versatz: 0, inhalt: 6000, unten: 5400), neueste: "b")
        let rows = [nachricht("a"), nachricht("b"), nachricht("direkt", eigen: true)]
        // Without the remembered id the same row is an own message of another device: no jump.
        let ohne = ende.zeilen(neuesteVorher: "b", jetzt: rows)
        #expect(!ohne)
        #expect(!ende.folgt)
        let sprung = ende.zeilen(neuesteVorher: "b", jetzt: rows, eigeneEreignisse: ["direkt"])
        #expect(sprung)
        #expect(ende.folgt)
    }

    @Test func knopfAntippenFuehrtAnsEndeUndBlendetAus() {
        var ende = amEnde()
        _ = ende.lage(Lage(versatz: 1800, inhalt: 3000, unten: 600), neueste: "b")
        let rows = [nachricht("a"), nachricht("b"), nachricht("c")]
        _ = ende.lage(Lage(versatz: 1800, inhalt: 3070, unten: 670), neueste: "c")
        #expect(ende.neue(zaehler(rows)) == 1)
        ende.ansEnde()
        #expect(!ende.knopfZeigen(unten: 670, nutzerRollt: false))
        // The jump lands: the end is in sight, the count is gone.
        _ = ende.lage(Lage(versatz: 2470, inhalt: 3070, unten: 0), neueste: "c")
        #expect(ende.neue(zaehler(rows)) == 0)
    }

    @Test func selbstAnsEndeScrollenBlendetAus() {
        var ende = amEnde()
        _ = ende.lage(Lage(versatz: 1800, inhalt: 3000, unten: 600), neueste: "b")
        let rows = [nachricht("a"), nachricht("b"), nachricht("c")]
        _ = ende.lage(Lage(versatz: 1800, inhalt: 3070, unten: 670), neueste: "c")
        #expect(ende.knopfZeigen(unten: 670, nutzerRollt: false))
        _ = ende.lage(Lage(versatz: 2300, inhalt: 3070, unten: 170), neueste: "c")
        _ = ende.lage(Lage(versatz: 2470, inhalt: 3070, unten: 0), neueste: "c")
        #expect(ende.folgt)
        #expect(!ende.knopfZeigen(unten: 0, nutzerRollt: false))
        #expect(ende.neue(zaehler(rows)) == 0)
    }

    @Test func einAnDerMarkeGeoeffneterChatZaehltAbDemStand() {
        // Opened above the end, the end was never in sight: what arrives after the opening state is counted.
        var ende = ChatEnde()
        ende.loslassen()
        _ = ende.lage(Lage(versatz: 800, inhalt: 3000, unten: 1600), neueste: "b")
        let rows = [nachricht("a"), nachricht("b"), nachricht("c")]
        _ = ende.lage(Lage(versatz: 800, inhalt: 3070, unten: 1670), neueste: "c")
        #expect(ende.neue(zaehler(rows)) == 1)
    }

    @Test func dieErstenZeilenSindKeinEigenerSprung() {
        var ende = ChatEnde()
        let schritt9 = ende.zeilen(neuesteVorher: nil, jetzt: [nachricht("a", eigen: true)])
        #expect(!schritt9)
    }

    @Test func derWechselInsFensterIstKeinEigenerSprungUndKeineAnkunft() {
        // Review 3.11.2026: the swap into the detached window replaced every row; its newest own message counted as
        // just sent and pulled the chat to the window's end, its newest foreign one set off the arrival glitch.
        var ende = ChatEnde()
        ende.loslassen()
        let live = [nachricht("x598"), nachricht("x599")]
        let fenster = [nachricht("f4"), nachricht("f5"), nachricht("f6", eigen: true)]
        let sprung = ende.zeilen(neuesteVorher: live.last?.id, jetzt: fenster)
        #expect(!sprung)
        #expect(NeueNachrichtenRegel.eingetroffen(vorher: live.map(\.id), jetzt: fenster).isEmpty)
        let fremd = [nachricht("f4"), nachricht("f5")]
        #expect(NeueNachrichtenRegel.eingetroffen(vorher: live.map(\.id), jetzt: fremd).isEmpty)
    }
}
