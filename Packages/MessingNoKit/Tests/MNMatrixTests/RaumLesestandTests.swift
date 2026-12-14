import Testing
@testable import MNMatrix

/// A room list diff re-reads only the rooms it names; every other trigger, changed inputs and a superseded refresh
/// read again, so no row keeps a stale read.
@Suite struct RaumLesestandTests {
    private typealias Stand = RaumLesestand<Int>
    private let leer = Stand.Eingaben(art: nil, ref: nil, gefunden: nil)

    private func lies(
        _ stand: inout Stand, _ werte: [String: Int], ids: Set<String>, jetzt: ContinuousClock.Instant = .now
    ) -> Set<String> {
        let auftrag = stand.auftrag(jetzt: jetzt)
        var gelesen: [String: (Int?, Stand.Eingaben)] = [:]
        for id in ids where stand.gespeichert(id, eingaben: leer, auftrag: auftrag) == nil {
            gelesen[id] = (werte[id], leer)
        }
        stand.speichere(gelesen, behalte: ids, auftrag: auftrag)
        return Set(gelesen.keys)
    }

    @Test func diffLiestNurGenannteRaeume() {
        var stand = Stand()
        let ids: Set = ["a", "b", "c"]
        #expect(lies(&stand, ["a": 1, "b": 1, "c": 1], ids: ids) == ids) // the first refresh reads everything
        stand.neu(["b"])
        #expect(lies(&stand, ["a": 2, "b": 2, "c": 2], ids: ids) == ["b"])
        let auftrag = stand.auftrag()
        #expect(stand.gespeichert("a", eingaben: leer, auftrag: auftrag) == .some(1))
        #expect(stand.gespeichert("b", eingaben: leer, auftrag: auftrag) == .some(2))
        #expect(lies(&stand, [:], ids: ids).isEmpty)
    }

    @Test func andererAnlassLiestAlles() {
        var stand = Stand()
        let ids: Set = ["a", "b"]
        _ = lies(&stand, ["a": 1, "b": 1], ids: ids)
        stand.alleNeu()
        #expect(lies(&stand, ["a": 2, "b": 2], ids: ids) == ids)
        #expect(lies(&stand, [:], ids: ids).isEmpty)
    }

    @Test func geaenderteEingabenLesenNeu() {
        var stand = Stand()
        _ = lies(&stand, ["a": 1], ids: ["a"])
        let anders = Stand.Eingaben(art: .dm, ref: nil, gefunden: nil)
        let auftrag = stand.auftrag()
        #expect(stand.gespeichert("a", eingaben: anders, auftrag: auftrag) == nil)
    }

    /// A mark set while a read runs stays until a read that started after it was stored.
    @Test func markeWaehrendDesLesensBleibt() {
        var stand = Stand()
        _ = lies(&stand, ["a": 1], ids: ["a"])
        stand.neu(["a"])
        let auftrag = stand.auftrag()
        stand.neu(["a"]) // a newer diff arrives during the read
        stand.speichere(["a": (2, leer)], behalte: ["a"], auftrag: auftrag)
        let naechster = stand.auftrag()
        #expect(stand.gespeichert("a", eingaben: leer, auftrag: naechster) == nil)
    }

    /// A full refresh asked for while a read runs is not settled by that read.
    @Test func alleNeuWaehrendDesLesensBleibt() {
        var stand = Stand()
        _ = lies(&stand, ["a": 1, "b": 1], ids: ["a", "b"])
        stand.neu(["a"])
        let auftrag = stand.auftrag()
        stand.alleNeu()
        stand.speichere(["a": (2, leer)], behalte: ["a", "b"], auftrag: auftrag)
        #expect(lies(&stand, ["a": 3, "b": 3], ids: ["a", "b"]) == ["a", "b"])
    }

    /// A failed read is not kept: the room is read again on the next refresh instead of staying hidden.
    @Test func fehlgeschlageneLesungBleibtNicht() {
        var stand = Stand()
        #expect(lies(&stand, ["a": 1], ids: ["a", "b"]) == ["a", "b"]) // "b" reads nil
        #expect(lies(&stand, ["b": 2], ids: ["a", "b"]) == ["b"])
        #expect(lies(&stand, [:], ids: ["a", "b"]).isEmpty)
    }

    /// A failed re-read drops the stored value instead of keeping the old row.
    @Test func fehlgeschlageneNeulesungVerwirftDenAltenWert() {
        var stand = Stand()
        _ = lies(&stand, ["a": 1], ids: ["a"])
        stand.neu(["a"])
        #expect(lies(&stand, [:], ids: ["a"]) == ["a"]) // reads nil
        #expect(stand.vorher("a") == 1)
        #expect(lies(&stand, ["a": 2], ids: ["a"]) == ["a"])
        #expect(stand.vorher("a") == 2)
        let vorher = stand.auftrag()
        stand.verwerfe("a")
        stand.speichere(["a": (3, leer)], behalte: ["a"], auftrag: vorher)
        #expect(stand.vorher("a") == nil)
        #expect(lies(&stand, ["a": 4], ids: ["a"]) == ["a"])
    }

    /// A full read dropped before it stored does not count: the next refresh reads everything again.
    @Test func verworfeneVolllesungZaehltNicht() {
        var stand = Stand()
        let start = ContinuousClock.now
        _ = lies(&stand, ["a": 1, "b": 1], ids: ["a", "b"], jetzt: start)
        _ = stand.auftrag(jetzt: start + Stand.vollIntervall) // dropped without `speichere`
        #expect(lies(&stand, ["a": 2, "b": 2], ids: ["a", "b"], jetzt: start + Stand.vollIntervall + .seconds(1)) == ["a", "b"])
    }

    @Test func leerenLiestAllesNeu() {
        var stand = Stand()
        _ = lies(&stand, ["a": 1], ids: ["a"])
        stand.leeren()
        #expect(lies(&stand, ["a": 2], ids: ["a"]) == ["a"])
    }

    /// `vollIntervall` after the last full read the next refresh reads everything, so a change no diff named cannot stay stale.
    @Test func volllesungNachDemIntervall() {
        var stand = Stand()
        let start = ContinuousClock.now
        _ = lies(&stand, ["a": 1, "b": 1], ids: ["a", "b"], jetzt: start)
        stand.neu(["a"])
        #expect(lies(&stand, ["a": 2], ids: ["a", "b"], jetzt: start + Stand.vollIntervall - .seconds(1)) == ["a"])
        #expect(lies(&stand, ["a": 3, "b": 3], ids: ["a", "b"], jetzt: start + Stand.vollIntervall) == ["a", "b"])
        #expect(lies(&stand, [:], ids: ["a", "b"], jetzt: start + Stand.vollIntervall + .seconds(1)).isEmpty)
    }

    /// A refresh superseded before it stored leaves its marks, so the next one reads those rooms.
    @Test func verworfenerLaufLaesstMarken() {
        var stand = Stand()
        _ = lies(&stand, ["a": 1, "b": 1], ids: ["a", "b"])
        stand.neu(["a"])
        _ = stand.auftrag() // read, then dropped without `speichere`
        #expect(lies(&stand, ["a": 3], ids: ["a", "b"]) == ["a"])
    }

    @Test func entfernteRaeumeVergessen() {
        var stand = Stand()
        _ = lies(&stand, ["a": 1, "b": 1], ids: ["a", "b"])
        _ = lies(&stand, [:], ids: ["a"])
        #expect(lies(&stand, ["b": 5], ids: ["a", "b"]) == ["b"])
    }
}

/// Report 16.11.2026: under a steady stream of diffs every refresh was superseded before it stored, a full read
/// started over each time and the list kept Friday's rows. A superseded read is kept, never over a later one.
@Suite struct RaumLesestandUeberholtTests {
    private typealias Stand = RaumLesestand<Int>
    private let leer = Stand.Eingaben(art: nil, ref: nil, gefunden: nil)

    @Test func eineUeberholteVolllesungZaehltUndNurDerGenannteRaumWirdNeuGelesen() {
        var stand = Stand()
        let ids: Set = ["a", "b", "c"]
        let auftrag = stand.auftrag() // the first refresh reads everything …
        stand.neu(["b"]) // … and a diff naming b supersedes it while it reads
        stand.speichere(["a": (1, leer), "b": (1, leer), "c": (1, leer)], behalte: ids, auftrag: auftrag)
        let naechster = stand.auftrag()
        #expect(stand.gespeichert("a", eingaben: leer, auftrag: naechster) == .some(1))
        #expect(stand.gespeichert("c", eingaben: leer, auftrag: naechster) == .some(1))
        #expect(stand.gespeichert("b", eingaben: leer, auftrag: naechster) == nil)
    }

    @Test func eineAeltereLesungUeberschreibtKeineNeuere() {
        var stand = Stand()
        _ = stand.auftrag()
        let alt = stand.auftrag()
        let neu = stand.auftrag()
        stand.speichere(["a": (2, leer)], behalte: ["a"], auftrag: neu)
        stand.speichere(["a": (1, leer)], behalte: ["a"], auftrag: alt) // the older refresh ends last
        #expect(stand.gespeichert("a", eingaben: leer, auftrag: stand.auftrag()) == .some(2))
    }

    /// Review: a newer read that failed holds its place, so an older refresh ending later cannot put back the row
    /// from before a leave; the room is read again.
    @Test func eineFehlgeschlageneNeuereLesungHaeltIhrenPlatz() {
        var stand = Stand()
        _ = stand.auftrag()
        let alt = stand.auftrag()
        stand.neu(["a"])
        let neu = stand.auftrag()
        stand.speichere(["a": (nil, leer)], behalte: ["a"], auftrag: neu)
        stand.speichere(["a": (1, leer)], behalte: ["a"], auftrag: alt)
        #expect(stand.gespeichert("a", eingaben: leer, auftrag: stand.auftrag()) == nil)
    }
}
