import Foundation
import MatrixRustSDK
import Testing
@testable import MNMatrix

/// Review W2-G2 M1: a borrowed background send reports success only with the server's answer from the send queue.
@Suite struct SendequittungTests {
    @Test func nurServerbestaetigungErneuertDieVorschauAuchOhneOffenenChat() async {
        let (raum, eingang) = AsyncStream<String>.makeStream()
        let listener = SendevorschauListener { id, event, txn in eingang.yield(id + event + txn) }
        listener.onUpdate(roomId: "a", update: .newLocalEvent(transactionId: "eins"))
        listener.onUpdate(roomId: "a", update: .cancelledLocalEvent(transactionId: "eins"))
        listener.onUpdate(roomId: "b", update: .sentEvent(transactionId: "zwei", eventId: "$b"))
        eingang.finish()
        var meldungen = [String]()
        for await id in raum { meldungen.append(id) }
        #expect(meldungen == ["b$bzwei"])
    }

    @Test func doppelteBestaetigungenLoesenNurEineAbfrageAus() {
        var abgleich = SendevorschauAbgleich()
        let ergebnisse = [
            abgleich.neu("r", event: nil, txn: "eins"),
            abgleich.neu("r", event: "$a", txn: "eins"),
            abgleich.neu("r", event: "$a", txn: nil),
            abgleich.neu("r", event: "$b", txn: "zwei"),
            abgleich.neu("r", event: "$b", txn: nil),
            abgleich.neu("andere", event: "$b", txn: "zwei"),
            abgleich.neu("r", event: nil, txn: nil)
        ]
        #expect(ergebnisse == [true, false, false, true, false, true, true])
        abgleich.fehlgeschlagen("r")
        let erneut = abgleich.neu("r", event: "$b", txn: "zwei")
        let andere = abgleich.neu("andere", event: "$b", txn: "zwei")
        #expect(erneut && !andere)
    }

    @Test func gleichemAbsenderUndZeitpunktBleibtLesbarerText() {
        let jetzt = Date(timeIntervalSince1970: 1000)
        let seite = LastMessagePage(events: [.init(id: "$b", isEncrypted: true, date: jetzt, sender: "kontakt"),
                                             .init(id: "$a", isEncrypted: true, date: jetzt, sender: "kontakt")], end: nil)
        let liste = LastMessage(date: jetzt, preview: "B", sender: "K", isOwn: false, senderID: "kontakt")
        let ersatz = LastMessage(date: jetzt, preview: "", sender: "K", isOwn: false, keyFailure: .unknown,
                                 eventID: "$b", senderID: "kontakt")
        let fund = seite.nachServerfolge(ersatz, gelistet: .init(liste))
        #expect(LatestFact.message(liste).completed(by: fund) == .message(liste))
        var alt = liste
        alt.eventID = "$a"
        alt.preview = "A"
        let erneut = seite.nachServerfolge(ersatz, gelistet: .init(liste), gelesen: alt)
        #expect(LatestFact.message(liste).completed(by: erneut) == .message(liste))
        let nachweis = seite.nachServerfolge(ersatz, gelistet: .init(alt), gelesen: alt)
        #expect(LatestFact.message(alt).completed(by: nachweis) == .message(nachweis))
    }

    @Test func dieServerfolgeZaehltBeiVorlaufUndZeitgleichheit() {
        let jetzt = Date(timeIntervalSince1970: 1000)
        for zeit in [jetzt, jetzt.addingTimeInterval(480)] {
            let seite = LastMessagePage(events: [.init(id: "$b", date: jetzt, sender: "ich"),
                                                 .init(id: "$x", date: zeit, sender: "andere"),
                                                 .init(id: "$a", date: zeit, sender: "kontakt")], end: nil)
            let antwort = LastMessage(date: jetzt, preview: "B", sender: "Du", isOwn: true, eventID: "$b", senderID: "ich")
            let alt = LastMessage(date: zeit, preview: "A", sender: "Kontakt", isOwn: false, senderID: "kontakt")
            let neu = LastMessage(date: zeit.addingTimeInterval(1), preview: "C", sender: "Kontakt", isOwn: false, senderID: "kontakt")
            let gelistet = LastMessagePage.Vorgaenger(alt)
            #expect(!LastMessageLookUp.listeIstAktuell(seite, bekannt: zeit, gelistet: gelistet))
            let gefunden = seite.nachServerfolge(antwort, gelistet: gelistet)
            #expect(LatestFact.message(alt).completed(by: gefunden) == .message(gefunden))
            #expect(LatestFact.message(neu).completed(by: gefunden) == .message(neu))
            var gleichzeitige = alt
            gleichzeitige.preview = "C"
            #expect(LatestFact.message(gleichzeitige).completed(by: gefunden) == .message(gleichzeitige))
            var runs = LastMessageRuns()
            _ = runs.isDue("r", LastMessageMarker(.message(alt), unread: 0))
            let aktualisieren = runs.isDue("r", LastMessageMarker(.message(gleichzeitige), unread: 0))
            #expect(aktualisieren)
        }
    }

    @Test func eineLangsameUhrLoeschtKeinenUngelesenenEingang() {
        let jetzt = Date(timeIntervalSince1970: 1000)
        let alt = LastMessage(date: jetzt.addingTimeInterval(60), preview: "A", sender: "Kontakt", isOwn: false)
        var raum = RoomSummary(id: "r", name: "R", network: .whatsapp, preview: "B",
                               timestamp: jetzt.addingTimeInterval(-60), unread: 2)
        raum.lookUpMarker = LastMessageMarker(.message(alt), unread: 2)
        #expect(!RoomUnread.applyWatermark(to: &raum, watermark: jetzt))
        #expect(raum.unread == 2)
        let gespeichert = raum.lesestandZeit
        #expect(gespeichert == raum.timestamp)
        raum.lastEventID = "$antwort"
        #expect(!RoomUnread.applyWatermark(to: &raum, watermark: gespeichert, gelesenesEreignis: "$fremd"))
        #expect(RoomUnread.applyWatermark(to: &raum, watermark: gespeichert, gelesenesEreignis: "$antwort"))
        var danach = RoomSummary(id: "r", name: "R", network: .whatsapp, preview: "C", timestamp: jetzt, unread: 1)
        danach.lastEventID = "$neu"
        #expect(!RoomUnread.applyWatermark(to: &danach, watermark: gespeichert, gelesenesEreignis: "$antwort"))
        #expect(danach.unread == 1)
    }

    @Test func ohneServerquittungKeinErfolg() async {
        let hoerer = Sendequittungshoerer()
        hoerer.sendenBeginnt()
        hoerer.onUpdate(update: .newLocalEvent(transactionId: "meins"))
        #expect(await hoerer.warte(frist: .milliseconds(50)) == nil, "nur eingereiht: kein Erfolg")
    }

    /// Review W2-G4b M1: an older echo still in the queue (replayed before or after the send began) or a second send
    /// in the same window makes the answer ambiguous; it is never taken as "sent".
    @Test func einZweitesEchoMachtDasErgebnisUnsicher() async {
        let vorher = Sendequittungshoerer()
        vorher.onUpdate(update: .newLocalEvent(transactionId: "alt"))
        vorher.sendenBeginnt()
        vorher.onUpdate(update: .newLocalEvent(transactionId: "meins"))
        vorher.onUpdate(update: .sentEvent(transactionId: "meins", eventId: "$1"))
        #expect(await vorher.warte(frist: .seconds(5)) == .unsicher)

        let spaet = Sendequittungshoerer()
        spaet.sendenBeginnt()
        spaet.onUpdate(update: .newLocalEvent(transactionId: "alt"))
        spaet.onUpdate(update: .newLocalEvent(transactionId: "meins"))
        spaet.onUpdate(update: .sentEvent(transactionId: "alt", eventId: "$alt"))
        #expect(await spaet.warte(frist: .seconds(5)) == .unsicher, "Wiederholung nach Sendebeginn: nie fremder Erfolg")

        // The review's case: two sends into one chat whose listeners both saw both echoes.
        let erster = Sendequittungshoerer(), zweiter = Sendequittungshoerer()
        for hoerer in [erster, zweiter] {
            hoerer.sendenBeginnt()
            hoerer.onUpdate(update: .newLocalEvent(transactionId: "A"))
            hoerer.onUpdate(update: .newLocalEvent(transactionId: "B"))
            hoerer.onUpdate(update: .sentEvent(transactionId: "A", eventId: "$a"))
        }
        #expect(await erster.warte(frist: .seconds(5)) == .unsicher)
        #expect(await zweiter.warte(frist: .seconds(5)) == .unsicher)
    }

    /// Review W2-G4b M1: two background sends into the same chat run one after another; the second starts only once
    /// the first has its answer.
    @MainActor
    @Test func zweiGleichzeitigeSendungenLaufenNacheinander() async {
        actor Liste {
            var eintraege: [String] = []
            func merke(_ schritt: String) { eintraege.append(schritt) }
        }
        let reihe = Sendereihe()
        let schritte = Liste()
        let (quittung, quittiere) = AsyncStream<Void>.makeStream()
        let (begonnen, meldeBeginn) = AsyncStream<Void>.makeStream()
        async let erste: Void = reihe.nacheinander {
            await schritte.merke("erste sendet")
            meldeBeginn.yield()
            for await _ in quittung { break }
            await schritte.merke("erste quittiert")
        }
        for await _ in begonnen { break }
        async let zweite: Void = reihe.nacheinander { await schritte.merke("zweite sendet") }
        for _ in 0..<20 { await Task.yield() }
        #expect(await schritte.eintraege == ["erste sendet"], "die zweite wartet")
        quittiere.yield()
        _ = await (erste, zweite)
        #expect(await schritte.eintraege == ["erste sendet", "erste quittiert", "zweite sendet"])
    }

    /// W2-G4c N1: the place goes straight to the next waiter; one arriving after the first ended queues behind it.
    @MainActor
    @Test func dieReiheLaesstNiemandenUeberholen() async {
        actor Liste {
            var eintraege: [String] = []
            func merke(_ schritt: String) { eintraege.append(schritt) }
        }
        let reihe = Sendereihe()
        let schritte = Liste()
        let (quittung, quittiere) = AsyncStream<Void>.makeStream()
        let (begonnen, meldeBeginn) = AsyncStream<Void>.makeStream()
        async let a: Void = reihe.nacheinander {
            meldeBeginn.yield()
            for await _ in quittung { break }
            await schritte.merke("A")
        }
        for await _ in begonnen { break }
        async let b: Void = reihe.nacheinander { await schritte.merke("B") }
        for _ in 0..<20 { await Task.yield() }
        quittiere.yield()
        await a
        await reihe.nacheinander { await schritte.merke("C") }
        await b
        #expect(await schritte.eintraege == ["A", "B", "C"])
    }

    /// Caller and background send wait for the same answer with their own deadlines; the background window's end
    /// wakes the waiters without inventing an answer.
    @Test func mehrereWartendeUndFensterende() async {
        let hoerer = Sendequittungshoerer()
        hoerer.sendenBeginnt()
        hoerer.onUpdate(update: .newLocalEvent(transactionId: "meins"))
        #expect(await hoerer.warte(frist: .milliseconds(20)) == nil, "Aufrufer: Frist vorbei, unterwegs")
        hoerer.onUpdate(update: .sentEvent(transactionId: "meins", eventId: "$1"))
        #expect(await hoerer.warte(frist: .seconds(5)) == .angenommen, "die Antwort bleibt gültig")
        let ohne = Sendequittungshoerer()
        ohne.scheitert()
        #expect(await ohne.warte(frist: .seconds(5)) == .abgelehnt)
    }

    /// W2-G4c M1: once the background window is given up, a later waiter does not wait its 25 s either, and the
    /// send knows not to start.
    @Test func aufgegebenGiltAuchFuerSpaetereWarter() async {
        let hoerer = Sendequittungshoerer()
        hoerer.gibAuf()
        let start = ContinuousClock.now
        #expect(await hoerer.warte(frist: .seconds(25)) == nil)
        #expect(start.duration(to: .now) < .seconds(5))
        #expect(hoerer.istAufgegeben)
    }

    /// W2-G4c M2: a failure that comes after the caller reported "unterwegs" is marked as unheard, so it is kept
    /// visible and reported instead of being aborted; one the caller still heard may be aborted as before.
    @Test func spaeterFehlschlagGiltAlsUngehoert() async {
        let spaet = Sendequittungshoerer()
        spaet.sendenBeginnt()
        spaet.onUpdate(update: .newLocalEvent(transactionId: "meins"))
        #expect(await spaet.warte(frist: .milliseconds(20), alsAufrufer: true) == nil)
        spaet.onUpdate(update: .sendError(transactionId: "meins", error: .genericApiError(msg: "M_FORBIDDEN"),
                                          isRecoverable: false))
        #expect(spaet.endgueltig == .abgelehnt)
        #expect(!spaet.aufruferHoerteAusgang, "kein Abbruch: der Nutzer hörte „wird noch gesendet“")

        let gleich = Sendequittungshoerer()
        gleich.sendenBeginnt()
        gleich.onUpdate(update: .newLocalEvent(transactionId: "meins"))
        // The failure must come while the caller waits: a detached sender could beat the registration under load (#53).
        async let antwort = gleich.warte(frist: .seconds(5), alsAufrufer: true)
        var runden = 0
        while !gleich.aufruferWartet, runden < 100_000 { await Task.yield(); runden += 1 }
        #expect(gleich.aufruferWartet, "der Aufrufer meldet sich an")
        gleich.onUpdate(update: .sendError(transactionId: "meins", error: .genericApiError(msg: "M_FORBIDDEN"),
                                           isRecoverable: false))
        #expect(await antwort == .abgelehnt)
        #expect(gleich.aufruferHoerteAusgang)
    }

    @Test func dieQuittungDesEigenenEchosZaehlt() async {
        let angenommen = Sendequittungshoerer()
        angenommen.sendenBeginnt()
        angenommen.onUpdate(update: .newLocalEvent(transactionId: "meins"))
        angenommen.onUpdate(update: .sentEvent(transactionId: "meins", eventId: "$1"))
        #expect(await angenommen.warte(frist: .seconds(5)) == .angenommen)

        let abgelehnt = Sendequittungshoerer()
        abgelehnt.sendenBeginnt()
        abgelehnt.onUpdate(update: .newLocalEvent(transactionId: "meins"))
        abgelehnt.onUpdate(update: .sendError(transactionId: "meins", error: .genericApiError(msg: "M_FORBIDDEN"),
                                              isRecoverable: false))
        #expect(await abgelehnt.warte(frist: .seconds(5)) == .abgelehnt, "Serverablehnung ist ein Fehler")
    }

    @Test func eineSpaeteQuittungWecktDenWartenden() async {
        let hoerer = Sendequittungshoerer()
        hoerer.sendenBeginnt()
        hoerer.onUpdate(update: .newLocalEvent(transactionId: "meins"))
        // Answered from another task, possibly after `warte` started waiting.
        Task.detached { hoerer.onUpdate(update: .sentEvent(transactionId: "meins", eventId: "$1")) }
        #expect(await hoerer.warte(frist: .seconds(5)) == .angenommen)
    }
}
