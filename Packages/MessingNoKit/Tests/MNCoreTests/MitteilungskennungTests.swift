import Foundation
import MNCore
import Testing

/// The memory in tests: plain bytes behind a lock, like the keychain entry.
final class MerkerImSpeicher: MitteilungsMerkerAblage, @unchecked Sendable {
    private let lock = NSLock()
    private var daten: Data?
    func merkerDaten() -> Data? { lock.withLock { daten } }
    func sichereMerkerDaten(_ neu: Data) { lock.withLock { daten = neu } }
}

@Suite struct MitteilungskennungTests {
    @Test func oneEventHasOneNameWithoutPlainText() {
        let a = Mitteilungskennung.fuer(raum: "!raum:labor.local", ereignis: "$e1")
        #expect(a == Mitteilungskennung.fuer(raum: "!raum:labor.local", ereignis: "$e1"))
        #expect(a != Mitteilungskennung.fuer(raum: "!raum:labor.local", ereignis: "$e2"))
        #expect(a.hasPrefix(Mitteilungskennung.praefix) && a.count == Mitteilungskennung.praefix.count + 32)
        #expect(!a.contains("raum") && !a.contains("labor") && !a.contains("!") && !a.contains("$"))
    }

    @Test func aMessageIsNamedByRoomAndServerTime() {
        let zeit = Date(timeIntervalSince1970: 1_800_000_000.123)
        let name = Mitteilungskennung.fuerNachricht(raum: "!r", ereignis: nil, serverzeit: zeit, absender: "Kontakt 1", text: "Ok")
        // What arrives later or changes for one message does not rename it (#34): event id, sender name, preview.
        #expect(name == Mitteilungskennung.fuerNachricht(raum: "!r", ereignis: "$e", serverzeit: zeit, absender: "Kontakt 1", text: "Ok"))
        #expect(name == Mitteilungskennung.fuerNachricht(raum: "!r", ereignis: nil, serverzeit: zeit, absender: "@k:labor.local", text: "Ok"))
        #expect(name == Mitteilungskennung.fuerNachricht(raum: "!r", ereignis: nil, serverzeit: zeit, absender: "Kontakt 1", text: "Sprachnachricht"))
        // The same "Ok" a millisecond later is a new message, and so is the same time in another room.
        #expect(name != Mitteilungskennung.fuerNachricht(raum: "!r", ereignis: nil, serverzeit: zeit.addingTimeInterval(0.001),
                                                         absender: "Kontakt 1", text: "Ok"))
        #expect(name != Mitteilungskennung.fuerNachricht(raum: "!s", ereignis: nil, serverzeit: zeit, absender: "Kontakt 1", text: "Ok"))
        #expect(!name.contains("Ok") && !name.contains("Kontakt") && !name.contains("1800000000"))
        // Two halves, room and time; an event's name has none and is never taken for a room's.
        #expect(name.hasPrefix(Mitteilungskennung.praefix) && name.count == Mitteilungskennung.praefix.count + 33)
        #expect(Mitteilungskennung.raumTeil(von: name).map { name.hasPrefix($0) } == true)
        #expect(Mitteilungskennung.raumTeil(von: name) == Mitteilungskennung.raumTeil(von:
            Mitteilungskennung.fuerNachricht(raum: "!r", ereignis: nil, serverzeit: zeit.addingTimeInterval(9), absender: nil, text: "")))
        #expect(Mitteilungskennung.raumTeil(von: Mitteilungskennung.fuer(raum: "!r", ereignis: "$e")) == nil)
        #expect(Mitteilungskennung.raumTeil(von: Mitteilungskennung.fuerWeb(konto: "k", tag: "t") ?? "") == nil)
        #expect(Mitteilungskennung.raumTeil(von: UUID().uuidString) == nil && Mitteilungskennung.raumTeil(von: "") == nil)
    }

    @Test func withoutAServerTimeTheEventOrTheStateNamesIt() {
        #expect(Mitteilungskennung.fuerNachricht(raum: "!r", ereignis: "$e", serverzeit: nil, absender: "x", text: "y")
            == Mitteilungskennung.fuer(raum: "!r", ereignis: "$e"))
        let ersatz = Mitteilungskennung.fuerNachricht(raum: "!r", ereignis: nil, serverzeit: nil, absender: "Kontakt 1", text: "Ok")
        #expect(ersatz == Mitteilungskennung.fuerNachricht(raum: "!r", ereignis: "", serverzeit: nil, absender: "Kontakt 1", text: "Ok"))
        #expect(ersatz != Mitteilungskennung.fuerNachricht(raum: "!r", ereignis: nil, serverzeit: nil, absender: "Kontakt 1", text: "Ja"))
        #expect(!ersatz.contains("Ok") && !ersatz.contains("Kontakt"))
    }

    @Test func aWebNoticeIsNamedOnlyByItsTag() {
        #expect(Mitteilungskennung.fuerWeb(konto: "k", tag: nil) == nil)
        #expect(Mitteilungskennung.fuerWeb(konto: "k", tag: "") == nil)
        #expect(Mitteilungskennung.fuerWeb(konto: "k", tag: "t") == Mitteilungskennung.fuerWeb(konto: "k", tag: "t"))
        #expect(Mitteilungskennung.fuerWeb(konto: "k", tag: "t") != Mitteilungskennung.fuerWeb(konto: "j", tag: "t"))
    }
}

@Suite struct MitteilungsMerkerTests {
    @Test func aRepeatIsNotNewAndTheBoundDropsTheOldest() {
        var merker = MitteilungsMerker()
        let erst = merker.merke("a")
        let wieder = merker.merke("a")
        let leer = merker.merke("")
        #expect(erst && !wieder && !leer)
        for nummer in 0 ..< MitteilungsMerker.grenze { merker.merke("n\(nummer)") }
        #expect(merker.kennungen.count == MitteilungsMerker.grenze)
        let verdraengt = merker.merke("a") // pushed out by 200 newer ones
        #expect(verdraengt)
    }

    /// One room list name per room: the last reported message. An earlier message's time may come again with a new
    /// message (two senders' clocks, a bridge that only knows seconds), and that one must show.
    @Test func aRoomsNewMessageReplacesItsEarlierName() {
        let zeit = Date(timeIntervalSince1970: 1_800_000_000)
        func name(_ raum: String, _ versatz: TimeInterval) -> String {
            Mitteilungskennung.fuerNachricht(raum: raum, ereignis: nil, serverzeit: zeit.addingTimeInterval(versatz), absender: nil, text: "")
        }
        let ereignis = Mitteilungskennung.fuer(raum: "!r", ereignis: "$e")
        var merker = MitteilungsMerker()
        let a = merker.merke(name("!r", 0))
        let aWieder = merker.merke(name("!r", 0))
        let andererRaum = merker.merke(name("!s", 0))
        let reaktion = merker.merke(ereignis)
        let b = merker.merke(name("!r", 1))
        #expect(a && !aWieder && andererRaum && reaktion && b)
        #expect(merker.kennungen == [name("!s", 0), ereignis, name("!r", 1)])
        let bWieder = merker.merke(name("!r", 1))
        let cZurZeitVonA = merker.merke(name("!r", 0))
        #expect(!bWieder && cZurZeitVonA)
        // The other room's and the event's names stay known.
        let andererRaumWieder = merker.merke(name("!s", 0))
        let reaktionWieder = merker.merke(ereignis)
        #expect(!andererRaumWieder && !reaktionWieder)
    }

    @Test func itSurvivesARestartAndADamagedValueStartsEmpty() {
        var merker = MitteilungsMerker()
        merker.merke("a")
        #expect(MitteilungsMerker(daten: merker.daten).kennungen == ["a"])
        #expect(MitteilungsMerker(daten: Data("kaputt".utf8)).kennungen.isEmpty)
        let zuViele = (0 ..< 500).map { "n\($0)" }
        #expect(MitteilungsMerker(kennungen: zuViele).kennungen == Array(zuViele.suffix(MitteilungsMerker.grenze)))
    }

    @Test func twoSimultaneousClaimsOfOneEventGiveOneWinner() {
        let ablage = MerkerImSpeicher()
        let gewonnen = NSLock()
        nonisolated(unsafe) var anzahl = 0
        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            if MitteilungsMerkerZugriff.beanspruche("e", ablage: ablage) { gewonnen.withLock { anzahl += 1 } }
        }
        #expect(anzahl == 1)
    }

    @Test func aReleasedClaimMayReportAgain() {
        let ablage = MerkerImSpeicher()
        #expect(MitteilungsMerkerZugriff.beanspruche("e", ablage: ablage))
        MitteilungsMerkerZugriff.gibFrei("e", ablage: ablage)
        #expect(MitteilungsMerkerZugriff.beanspruche("e", ablage: ablage))
    }

    /// Cached async storage loads at most once from the underlying store, persists off the main thread, and drops
    /// queued writes on sign-out (`zuruecksetzen`) so nothing lands after a clear.
    @MainActor @Test func asyncCacheLoadsOnceWritesOffMainThreadAndHonoursSignOut() {
        final class ZaehlendeAblage: MitteilungsMerkerAblage, @unchecked Sendable {
            private let lock = NSLock()
            private var daten: Data?
            private(set) var leseAufrufe = 0
            private(set) var schreibAufrufe = 0
            private(set) var schreibAufMainThread = false
            var sperreBeimSchreiben: DispatchSemaphore?
            var beimErstenSchreiben: DispatchSemaphore?
            let merkerSpeicher: MitteilungsMerkerSpeicher?

            init(speicher: MitteilungsMerkerSpeicher) { self.merkerSpeicher = speicher }

            func merkerDaten() -> Data? {
                lock.withLock {
                    leseAufrufe += 1
                    return daten
                }
            }

            func sichereMerkerDaten(_ neu: Data) {
                let (signal, sperre) = lock.withLock { () -> (DispatchSemaphore?, DispatchSemaphore?) in
                    let s = beimErstenSchreiben
                    beimErstenSchreiben = nil
                    let w = sperreBeimSchreiben
                    sperreBeimSchreiben = nil
                    return (s, w)
                }
                signal?.signal()
                sperre?.wait()
                lock.withLock {
                    schreibAufrufe += 1
                    if Thread.isMainThread { schreibAufMainThread = true }
                    daten = neu
                }
            }

            func leeren() { lock.withLock { daten = nil } }
        }

        let speicher = MitteilungsMerkerSpeicher(asynchron: true)
        let ablage = ZaehlendeAblage(speicher: speicher)

        for i in 0 ..< 20 {
            #expect(MitteilungsMerkerZugriff.beanspruche("k-\(i)", ablage: ablage))
        }
        #expect(!MitteilungsMerkerZugriff.beanspruche("k-0", ablage: ablage))
        speicher.abwarten()

        #expect(ablage.leseAufrufe == 1)
        #expect(ablage.schreibAufrufe >= 1)
        #expect(!ablage.schreibAufMainThread)

        // A fresh cache reading the persisted bytes remembers all 20 claims.
        let nachStart = MitteilungsMerkerSpeicher(asynchron: false)
        let neu = ZaehlendeAblage(speicher: nachStart)
        if let daten = ablage.merkerDaten() { neu.sichereMerkerDaten(daten) }
        #expect(!MitteilungsMerkerZugriff.beanspruche("k-19", ablage: neu))

        // Release persists and allows claiming again.
        MitteilungsMerkerZugriff.gibFrei("k-19", ablage: ablage)
        speicher.abwarten()
        #expect(MitteilungsMerkerZugriff.beanspruche("k-19", ablage: ablage))
        speicher.abwarten()

        // Sign-out safety: block an in-flight write, enqueue more claims, then reset + clear.
        let imSchreiben = DispatchSemaphore(value: 0)
        let weiter = DispatchSemaphore(value: 0)
        ablage.beimErstenSchreiben = imSchreiben
        ablage.sperreBeimSchreiben = weiter
        #expect(MitteilungsMerkerZugriff.beanspruche("vor-abmeldung-1", ablage: ablage))
        imSchreiben.wait()
        #expect(MitteilungsMerkerZugriff.beanspruche("vor-abmeldung-2", ablage: ablage))

        let fertig = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            speicher.zuruecksetzen()
            ablage.leeren()
            fertig.signal()
        }
        weiter.signal()
        fertig.wait()
        speicher.abwarten()

        #expect(ablage.merkerDaten() == nil, "nach Sign-out darf kein nachlaufender Write den Merker wiederherstellen")
        #expect(MitteilungsMerkerZugriff.beanspruche("vor-abmeldung-1", ablage: ablage))
        speicher.abwarten()
    }
}

/// The extension's rule, step by step as `didReceive` and `finish` run it.
@Suite struct PushMeldungTests {
    @Test func aSecondPushOfTheSameEventStaysEmpty() {
        let ablage = MerkerImSpeicher()
        let erster = PushMeldung.entscheide(raum: "!r", ereignis: "$e", pausiert: false, ablage: ablage)
        #expect(erster == .zeigen(kennung: Mitteilungskennung.fuer(raum: "!r", ereignis: "$e")))
        #expect(PushMeldung.entscheide(raum: "!r", ereignis: "$e", pausiert: false, ablage: ablage) == .leer)
        #expect(PushMeldung.entscheide(raum: "!r", ereignis: "$f", pausiert: false, ablage: ablage) != .leer)
    }

    @Test func twoSimultaneousPushesAlertOnce() {
        let ablage = MerkerImSpeicher()
        let lock = NSLock()
        nonisolated(unsafe) var gezeigt = 0
        DispatchQueue.concurrentPerform(iterations: 2) { _ in
            if case .zeigen = PushMeldung.entscheide(raum: "!r", ereignis: "$e", pausiert: false, ablage: ablage) {
                lock.withLock { gezeigt += 1 }
            }
        }
        #expect(gezeigt == 1)
    }

    @Test func aPushDuringThePauseClaimsNothing() {
        let ablage = MerkerImSpeicher()
        #expect(PushMeldung.entscheide(raum: "!r", ereignis: "$e", pausiert: true, ablage: ablage) == .leer)
        #expect(PushMeldung.entscheide(raum: "!r", ereignis: "$e", pausiert: false, ablage: ablage) != .leer)
    }

    /// The issue's sequence on the iPhone, as far as the extension decides it: ten events, „Ok“ twice as two events,
    /// every push delivered twice (a second pusher, a resend) and one of them a third time after the others. Ten show.
    @Test func tenEventsPushedRepeatedlyShowTenTimes() {
        let ablage = MerkerImSpeicher()
        let ereignisse = (1 ... 10).map { "$erfunden-\($0)" } // texts never reach the rule: two „Ok“ are two event ids
        var gezeigt = 0
        for ereignis in ereignisse + ereignisse + [ereignisse[3]] {
            if case .zeigen(let kennung) = PushMeldung.entscheide(raum: "!r", ereignis: ereignis, pausiert: false, ablage: ablage) {
                gezeigt += 1
                PushMeldung.abschluss(kennung: kennung, zeigt: true, ablage: ablage)
            }
        }
        #expect(gezeigt == 10)
    }

    @Test func anEmptyHandOverReleasesItsClaimAShownOneKeepsIt() {
        let ablage = MerkerImSpeicher()
        guard case .zeigen(let kennung) = PushMeldung.entscheide(raum: "!r", ereignis: "$e", pausiert: false, ablage: ablage) else {
            Issue.record("first push must show"); return
        }
        PushMeldung.abschluss(kennung: kennung, zeigt: false, ablage: ablage)
        guard case .zeigen(let wieder) = PushMeldung.entscheide(raum: "!r", ereignis: "$e", pausiert: false, ablage: ablage) else {
            Issue.record("released event must show again"); return
        }
        PushMeldung.abschluss(kennung: wieder, zeigt: true, ablage: ablage)
        #expect(PushMeldung.entscheide(raum: "!r", ereignis: "$e", pausiert: false, ablage: ablage) == .leer)
    }
}
