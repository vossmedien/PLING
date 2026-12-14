import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// Issue #87: planned refreshes run one at a time, but a pass that hangs on a read never holds the list.
@Suite @MainActor struct RefreshWacheTests {
    @MainActor private final class Zaehler {
        var durchlaeufe = 0
        var pakete: [Int] = []
    }

    @Test func listenPaketeBleibenInReihenfolgeUndBleibenBeiIhrerAnmeldung() async throws {
        let zaehler = Zaehler()
        let alt = RoomListListener { zaehler.pakete.append($0.count) }
        alt.onUpdate(roomEntriesUpdate: [.clear])
        alt.beenden() // The queued packet has not reached the main actor yet.
        let neu = RoomListListener { zaehler.pakete.append($0.count) }
        defer { neu.beenden() }
        for nummer in 2 ... 20 {
            neu.onUpdate(roomEntriesUpdate: Array(repeating: .clear, count: nummer))
        }
        let angekommen = await Warten.bis { zaehler.pakete.last == 20 }
        try #require(angekommen)
        #expect(zaehler.pakete == Array(2 ... 20))
    }

    @Test func einHaengenderDurchlaufHaeltDieNaechsteAnfrageNichtAuf() async throws {
        let lab = try VerlassenUmgebung(ownUserID: "@ich:lab.invalid")
        defer { lab.entferneDateien() }
        let tor = VerlassenTor()
        let zaehler = Zaehler()
        lab.inbox.labNachRaumLesung = {
            zaehler.durchlaeufe += 1
            if zaehler.durchlaeufe == 1 { await tor.warten() }
        }
        // A read mark from another device asks for a refresh; the first pass then hangs after its reads.
        lab.inbox.applyReadMark(roomID: "!a:lab.invalid", kind: "read", at: Date(timeIntervalSince1970: 1_000))
        let haengt = await Warten.bis { tor.wartet }
        try #require(haengt)
        // A request while it hangs starts the next pass after the watch's limit instead of waiting for good.
        lab.inbox.applyReadMark(roomID: "!b:lab.invalid", kind: "read", at: Date(timeIntervalSince1970: 1_001))
        let zweiter = await Warten.bis { zaehler.durchlaeufe >= 2 }
        tor.oeffnen()
        #expect(zweiter)
    }
}
