import Foundation
import Testing
import MNCockpit
import MNCockpitMatrix
@testable import MNMatrix

/// Product 16.11.–20.11.: the sign-out of the main account removed the cockpit service's folder and left its
/// keychain entries. From its next start on the service had no Matrix connection, wrote nothing anywhere, and Pling
/// showed "Dienst nicht erreichbar" for days.
@Suite struct CockpitDienstVerlustTests {
    /// The cockpit folder as it is on a Mac with a running service: Pling's own history next to the service's state.
    private func cockpitOrdner() throws -> URL {
        let ordner = FileManager.default.temporaryDirectory
            .appendingPathComponent("cockpit-verlust-\(UUID().uuidString)", isDirectory: true)
        let dateien = ["zustand.bin", "dienst.sock", "dienst/dienst.json", "dienst/zustand/zustand.bin",
                       "dienst/matrix/data/matrix-sdk-crypto.sqlite3", "dienst/matrix/cache/matrix-sdk-event-cache.sqlite3"]
        for name in dateien {
            let datei = ordner.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: datei.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("erfunden".utf8).write(to: datei)
        }
        return ordner
    }

    private func vorhanden(_ ordner: URL, _ name: String) -> Bool {
        FileManager.default.fileExists(atPath: ordner.appendingPathComponent(name).path)
    }

    @Test func abmeldenLaesstDenDienststandStehen() throws {
        let ordner = try cockpitOrdner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        SignOutCleanup.removeCockpitAppData(in: ordner)
        // Pling's own history of the account is gone …
        #expect(!vorhanden(ordner, "zustand.bin"))
        // … and everything the service needs to start again is still there: configuration, SDK store, its own state.
        for name in ["dienst/dienst.json", "dienst/zustand/zustand.bin", "dienst.sock",
                     "dienst/matrix/data/matrix-sdk-crypto.sqlite3", "dienst/matrix/cache/matrix-sdk-event-cache.sqlite3"] {
            #expect(vorhanden(ordner, name), "\(name) gehört dem Dienst")
        }
    }

    @Test func abmeldenOhneCockpitOrdnerLegtNichtsAn() {
        let ordner = FileManager.default.temporaryDirectory
            .appendingPathComponent("cockpit-verlust-\(UUID().uuidString)", isDirectory: true)
        SignOutCleanup.removeCockpitAppData(in: ordner)
        #expect(!FileManager.default.fileExists(atPath: ordner.path))
    }

    /// What the service found on 20.11.: the session still in the keychain, configuration and store gone.
    @Test func sitzungOhneKonfigurationIstVerlorenNichtUneingerichtet() {
        #expect(CockpitDienstStand.lesen(konfiguriert: false, sitzung: true, speicher: false) == .verloren("konfiguration"))
        // A setup interrupted before its room: session and store are there, the setup's sign-in resumes with them.
        #expect(CockpitDienstStand.lesen(konfiguriert: false, sitzung: true, speicher: true) == .nichtEingerichtet)
    }

    /// A configuration whose SDK store is gone must not be restored into an empty store (new keys under the old
    /// device ID, #62).
    @Test func konfigurationOhneSpeicherIstVerloren() {
        #expect(CockpitDienstStand.lesen(konfiguriert: true, sitzung: true, speicher: false) == .verloren("speicher"))
        #expect(CockpitDienstStand.lesen(konfiguriert: true, sitzung: false, speicher: false) == .verloren("speicher"))
    }

    @Test func vollstaendigerUndLeererStand() {
        #expect(CockpitDienstStand.lesen(konfiguriert: true, sitzung: true, speicher: true) == .bereit)
        // The keychain may be unreadable for a moment at the start; the start's own retries decide that.
        #expect(CockpitDienstStand.lesen(konfiguriert: true, sitzung: false, speicher: true) == .bereit)
        #expect(CockpitDienstStand.lesen(konfiguriert: false, sitzung: false, speicher: false) == .nichtEingerichtet)
        #expect(CockpitDienstStand.lesen(konfiguriert: false, sitzung: false, speicher: true) == .nichtEingerichtet)
    }

    /// Settings › Cockpit shows the service's problem through `CockpitFehlerMeldung`; both sentences arrive as written.
    @Test func meldungenKommenUnveraendertInDenEinstellungenAn() {
        for text in [CockpitDienstStand.verlorenText, CockpitVerbindungsWache.problemText] {
            let meldung = CockpitFehlerMeldung.aus(roh: text)
            #expect(meldung.art == .hinweis)
            #expect(meldung.text == text)
        }
    }
}

/// The service's watch over its Matrix connection: when it counts as dead and when the next reconnect is due.
@Suite struct CockpitRaumMeldungTests {
    private func raum(beigetreten: Int = 2, verschluesselt: Bool = true, ehemalige: Bool = false) -> CockpitRoomFacts {
        CockpitRoomFacts(roomID: "!raum:labor", registered: true, encrypted: verschluesselt, creatorIsService: true,
                         joinedMembers: beigetreten, hadFormerMembers: ehemalige, tombstoned: false,
                         userID: "@nutzer:labor", serviceUserID: "@dienst:labor")
    }

    @Test func nutzbarerRaumIstEineKurzeZeile() {
        #expect(CockpitRaumMeldung.zeile(raum()) == "raum nutzbar=ja")
    }

    @Test func gesperrterRaumNenntDenGrundOhneKennungen() {
        let zeile = CockpitRaumMeldung.zeile(raum(beigetreten: 1))
        #expect(zeile == "raum gesperrt beigetreten=1 verschluesselt=ja ersteller-dienst=ja ehemalige=nein "
            + "fremde=nein abgeloest=nein")
        #expect(!zeile.contains("labor"))
        #expect(CockpitRaumMeldung.zeile(raum(verschluesselt: false, ehemalige: true)).contains("verschluesselt=nein"))
    }

    @Test func fehlendeFaktenSindBenannt() {
        #expect(CockpitRaumMeldung.zeile(nil) == "raum fakten=fehlen")
    }
}

@Suite struct CockpitZeitgrenzeTests {
    @Test func einAufrufInDerZeitLiefertSeinErgebnis() async throws {
        #expect(try await CockpitZeitgrenze.mit(.seconds(30)) { 7 } == 7)
    }

    @Test func einFehlerDesAufrufsKommtUnveraendertAn() async {
        await #expect(throws: CockpitTransportError.self) {
            try await CockpitZeitgrenze.mit(.seconds(30)) { () async throws -> Int in
                throw CockpitTransportError.roomMissing
            }
        }
    }

    /// The send that never returns (21.11.): the limit ends the wait and says after how long.
    @Test func einAufrufDerNieZurueckkehrtEndetAnDerGrenze() async {
        // The stream ends only with its continuation, which lives until the end of this test.
        let (nie, halt) = AsyncStream<Void>.makeStream()
        await #expect(throws: CockpitZeitgrenzeUeberschritten(sekunden: 0)) {
            try await CockpitZeitgrenze.mit(.milliseconds(20)) { () async throws -> Int in
                for await _ in nie {}
                return 1
            }
        }
        halt.finish()
    }
}

@Suite struct CockpitZeitgrenzeWartenTests {
    /// A send that outlived the limit is waited for again, not started twice; its late result still counts.
    @Test func eineUeberschritteneAufgabeLiefertBeimNaechstenWartenIhrErgebnis() async throws {
        let (freigabe, geben) = AsyncStream<Void>.makeStream()
        let aufgabe = Task<String, any Error> {
            for await _ in freigabe { break }
            return "ereignis"
        }
        await #expect(throws: CockpitZeitgrenzeUeberschritten(sekunden: 0)) {
            try await CockpitZeitgrenze.warte(auf: aufgabe, grenze: .milliseconds(20))
        }
        geben.yield()
        geben.finish()
        #expect(try await CockpitZeitgrenze.warte(auf: aufgabe, grenze: .seconds(30)) == "ereignis")
    }

    /// Stopping the service is no timeout: no log line, no send failure for the watch.
    @Test func einAbgebrochenerAufruferBekommtKeineZeitgrenze() async {
        let (nie, halt) = AsyncStream<Void>.makeStream()
        let warten = Task {
            try await CockpitZeitgrenze.mit(.seconds(30)) { () async throws -> Int in
                for await _ in nie {}
                return 1
            }
        }
        warten.cancel()
        await #expect(throws: CancellationError.self) { try await warten.value }
        halt.finish()
    }
}

@Suite struct CockpitMitgliederFrischeTests {
    private let jetzt = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func einNeuerTransportLiestImmer() {
        #expect(CockpitMitgliederFrische.faellig(nutzbar: true, geladen: nil, jetzt: jetzt))
        #expect(CockpitMitgliederFrische.faellig(nutzbar: false, geladen: nil, jetzt: jetzt))
    }

    @Test func gesperrterRaumLiestJedeMinute() {
        let vor59 = jetzt.addingTimeInterval(-59), vor60 = jetzt.addingTimeInterval(-60)
        #expect(!CockpitMitgliederFrische.faellig(nutzbar: false, geladen: vor59, jetzt: jetzt))
        #expect(CockpitMitgliederFrische.faellig(nutzbar: false, geladen: vor60, jetzt: jetzt))
    }

    @Test func nutzbarerRaumLiestAlleFuenfMinuten() {
        let vor299 = jetzt.addingTimeInterval(-299), vor300 = jetzt.addingTimeInterval(-300)
        #expect(!CockpitMitgliederFrische.faellig(nutzbar: true, geladen: vor299, jetzt: jetzt))
        #expect(CockpitMitgliederFrische.faellig(nutzbar: true, geladen: vor300, jetzt: jetzt))
    }
}

@Suite struct CockpitRaumMitgliederTests {
    private let nutzer = "@nutzer:labor", dienst = "@dienst:labor"

    private func zaehle(lokal: [String: CockpitMitgliedschaft],
                        server: [String: CockpitMitgliedschaft]?) -> CockpitRaumMitglieder.Zaehlung {
        CockpitRaumMitglieder.zaehle(lokal: lokal, server: server, userID: nutzer, serviceUserID: dienst)
    }

    /// 21.11.: the store still held the invitation, the server counted two joined members.
    @Test func derServerKenntDenBeitrittDenDerSpeicherNochNichtHat() {
        let lokal: [String: CockpitMitgliedschaft] = [dienst: .join, nutzer: .invite]
        #expect(zaehle(lokal: lokal, server: nil) == .init(beigetreten: 1, ehemalige: false, fremde: false))
        #expect(zaehle(lokal: lokal, server: [dienst: .join, nutzer: .join])
            == .init(beigetreten: 2, ehemalige: false, fremde: false))
    }

    @Test func ohneServerlisteZaehltDerSpeicherWieBisher() {
        #expect(zaehle(lokal: [dienst: .join, nutzer: .join], server: nil)
            == .init(beigetreten: 2, ehemalige: false, fremde: false))
        #expect(zaehle(lokal: [dienst: .join, nutzer: .leave], server: nil)
            == .init(beigetreten: 1, ehemalige: true, fremde: false))
        #expect(zaehle(lokal: [dienst: .join, nutzer: .join, "@dritter:labor": .invite], server: nil).fremde)
        #expect(zaehle(lokal: [dienst: .join, nutzer: .knock], server: nil).fremde)
    }

    @Test func einFremderOderEinAustrittInNurEinerQuelleSperrt() {
        let beide: [String: CockpitMitgliedschaft] = [dienst: .join, nutzer: .join]
        #expect(zaehle(lokal: beide, server: [dienst: .join, nutzer: .join, "@dritter:labor": .join]).fremde)
        #expect(zaehle(lokal: [dienst: .join, nutzer: .join, "@dritter:labor": .join], server: beide).fremde)
        #expect(zaehle(lokal: beide, server: [dienst: .join, nutzer: .leave])
            == .init(beigetreten: 1, ehemalige: true, fremde: false))
        #expect(zaehle(lokal: [dienst: .join, nutzer: .ban], server: beide).ehemalige)
    }

    @Test func dieAnfrageTraegtDasTokenNurImKopf() throws {
        let anfrage = try #require(CockpitRaumMitglieder.anfrage(homeserver: "https://labor.invalid/",
                                                                 raum: "!raum:labor", token: "labor-wert"))
        #expect(anfrage.url?.absoluteString == "https://labor.invalid/_matrix/client/v3/rooms/%21raum%3Alabor/members")
        #expect(anfrage.value(forHTTPHeaderField: "Authorization") == "Bearer labor-wert")
        #expect(anfrage.httpMethod == "GET")
    }

    @Test func dieAntwortWirdNurBeiErfolgGelesen() throws {
        let antwort = Data("""
        {"chunk": [
          {"type": "m.room.member", "state_key": "@dienst:labor", "content": {"membership": "join"}},
          {"type": "m.room.member", "state_key": "@nutzer:labor", "content": {"membership": "join"}},
          {"type": "m.room.member", "state_key": "@dritter:labor", "content": {"membership": "unbekannt"}},
          {"type": "m.room.name", "state_key": "", "content": {"name": "x"}}
        ]}
        """.utf8)
        #expect(CockpitRaumMitglieder.lies(antwort: antwort, status: 200)
            == [dienst: .join, nutzer: .join, "@dritter:labor": .sonst])
        #expect(CockpitRaumMitglieder.lies(antwort: antwort, status: 401) == nil)
        #expect(CockpitRaumMitglieder.lies(antwort: Data("{}".utf8), status: 200) == nil)
    }
}

@Suite struct CockpitVerbindungsWacheTests {
    private let anfang = Date(timeIntervalSince1970: 1_795_000_000)

    private func lage(_ sync: CockpitVerbindungsLage.Sync, seit: TimeInterval = 0, laufzeit: Bool = true,
                      sendefehler: Int = 0, ersterFehler: TimeInterval? = nil, gesendet: TimeInterval? = nil,
                      kurzeLaeufe: Int = 0, serverErreichbar: Bool = true) -> CockpitVerbindungsLage {
        CockpitVerbindungsLage(sync: sync, syncSeit: anfang.addingTimeInterval(seit), laufzeitVollstaendig: laufzeit,
                               sendefehler: sendefehler,
                               ersterSendefehler: ersterFehler.map { anfang.addingTimeInterval($0) },
                               letzterErfolg: gesendet.map { anfang.addingTimeInterval($0) },
                               kurzeLaeufe: kurzeLaeufe, serverErreichbar: serverErreichbar)
    }

    private func nach(_ sekunden: TimeInterval) -> Date { anfang.addingTimeInterval(sekunden) }

    @Test func laufenderSyncMitLaufzeitIstGesund() {
        #expect(CockpitVerbindungsWache.befund(lage(.laeuft), jetzt: nach(3_600)) == .gesund)
    }

    @Test func beendeterOderFehlerhafterSyncIstSofortTot() {
        #expect(CockpitVerbindungsWache.befund(lage(.fehler), jetzt: nach(0)) == .krank("sync-fehler"))
        #expect(CockpitVerbindungsWache.befund(lage(.beendet), jetzt: nach(0)) == .krank("sync-beendet"))
    }

    @Test func startUndGetrenntBekommenIhreZeit() {
        #expect(CockpitVerbindungsWache.befund(lage(.startet), jetzt: nach(60)) == .abwarten)
        #expect(CockpitVerbindungsWache.befund(lage(.startet), jetzt: nach(61)) == .krank("sync-startet-nicht"))
        // The SDK's offline mode reconnects on its own; only a long separation is the service's to repair.
        #expect(CockpitVerbindungsWache.befund(lage(.getrennt), jetzt: nach(120)) == .abwarten)
        #expect(CockpitVerbindungsWache.befund(lage(.getrennt), jetzt: nach(121)) == .krank("sync-getrennt"))
    }

    /// Review 20.11. (6): without a network a new client cannot help, and its rebuild would drop the held events.
    @Test func getrenntOhneErreichbarenServerWartetAufDasSDK() {
        #expect(CockpitVerbindungsWache.befund(lage(.getrennt, serverErreichbar: false), jetzt: nach(7_200)) == .abwarten)
    }

    /// Review 20.11. (4): a server that refuses the session lets the sync cycle many times a second.
    @Test func flatternderSyncIstTot() {
        #expect(CockpitVerbindungsWache.befund(lage(.laeuft, kurzeLaeufe: 4), jetzt: nach(3_600)) == .gesund)
        #expect(CockpitVerbindungsWache.befund(lage(.laeuft, kurzeLaeufe: 5), jetzt: nach(3_600)) == .krank("sync-flattert"))
        #expect(CockpitVerbindungsWache.befund(lage(.getrennt, kurzeLaeufe: 5), jetzt: nach(1)) == .krank("sync-flattert"))
    }

    /// Review 20.11. (1): the SDK reports `running` right before a start fails; only a sync that held or an event
    /// that went out proves the connection.
    @Test func laufenderSyncBeweistSichErstDurchHaltenOderSenden() {
        #expect(CockpitVerbindungsWache.befund(lage(.laeuft), jetzt: nach(59)) == .abwarten)
        #expect(CockpitVerbindungsWache.befund(lage(.laeuft), jetzt: nach(60)) == .gesund)
        #expect(CockpitVerbindungsWache.befund(lage(.laeuft, gesendet: 2), jetzt: nach(3)) == .gesund)
        // An event from before this sync proves nothing about it.
        #expect(CockpitVerbindungsWache.befund(lage(.laeuft, seit: 10, gesendet: 2), jetzt: nach(13)) == .abwarten)
    }

    /// 20.11.: a process that runs, holds its socket and has neither room nor engine is not healthy.
    @Test func laufenderSyncOhneLaufzeitIstNachFristTot() {
        #expect(CockpitVerbindungsWache.befund(lage(.laeuft, laufzeit: false), jetzt: nach(45)) == .abwarten)
        #expect(CockpitVerbindungsWache.befund(lage(.laeuft, laufzeit: false), jetzt: nach(46)) == .krank("raum-fehlt"))
    }

    @Test func toterHerzschlagTrotzLaufendemSync() {
        // Two failed sends, or three within the patience, wait; three over more than 90 s are a dead heartbeat.
        #expect(CockpitVerbindungsWache.befund(lage(.laeuft, sendefehler: 2, ersterFehler: 0), jetzt: nach(600)) == .abwarten)
        #expect(CockpitVerbindungsWache.befund(lage(.laeuft, sendefehler: 3, ersterFehler: 0), jetzt: nach(90)) == .abwarten)
        #expect(CockpitVerbindungsWache.befund(lage(.laeuft, sendefehler: 3, ersterFehler: 0), jetzt: nach(91))
            == .krank("herzschlag-tot"))
    }

    /// ARCHITEKTUR §1.2: 5 s, 30 s, 5 min, then every 15 min.
    @Test func neuverbindenFolgtDemBackoff() {
        var wache = CockpitVerbindungsWache()
        let tot = lage(.fehler)
        #expect(wache.schritt(tot, jetzt: nach(0)) == .warten(grund: "sync-fehler", nochSekunden: 5))
        #expect(wache.schritt(tot, jetzt: nach(4)) == .warten(grund: "sync-fehler", nochSekunden: 1))
        #expect(wache.schritt(tot, jetzt: nach(5)) == .neuVerbinden(versuch: 1, grund: "sync-fehler"))
        #expect(wache.schritt(tot, jetzt: nach(34)) == .warten(grund: "sync-fehler", nochSekunden: 1))
        #expect(wache.schritt(tot, jetzt: nach(35)) == .neuVerbinden(versuch: 2, grund: "sync-fehler"))
        #expect(wache.schritt(tot, jetzt: nach(334)) == .warten(grund: "sync-fehler", nochSekunden: 1))
        #expect(wache.schritt(tot, jetzt: nach(335)) == .neuVerbinden(versuch: 3, grund: "sync-fehler"))
        #expect(wache.schritt(tot, jetzt: nach(1_235)) == .neuVerbinden(versuch: 4, grund: "sync-fehler"))
        #expect(wache.schritt(tot, jetzt: nach(2_134)) == .warten(grund: "sync-fehler", nochSekunden: 1))
        #expect(wache.schritt(tot, jetzt: nach(2_135)) == .neuVerbinden(versuch: 5, grund: "sync-fehler"))
    }

    /// After a reconnect the new sync starts; that is no new death and no recovery until it runs.
    @Test func nachNeuverbindenZaehltDerStartNichtAlsGesund() {
        var wache = CockpitVerbindungsWache()
        _ = wache.schritt(lage(.fehler), jetzt: nach(0))
        #expect(wache.schritt(lage(.fehler), jetzt: nach(5)) == .neuVerbinden(versuch: 1, grund: "sync-fehler"))
        #expect(wache.schritt(lage(.startet, seit: 5), jetzt: nach(10)) == .nichts)
        #expect(wache.versuche == 1)
        #expect(wache.schritt(lage(.laeuft, seit: 12), jetzt: nach(15)) == .nichts)
        #expect(wache.schritt(lage(.laeuft, seit: 12), jetzt: nach(72)) == .gesundet(versuche: 1))
        #expect(wache.krankSeit == nil)
        #expect(wache.schritt(lage(.laeuft, seit: 12), jetzt: nach(80)) == .nichts)
    }

    /// Review 20.11. (1): a connection that comes back and dies again climbs the backoff instead of starting it anew.
    @Test func wiederkehrenderTodSteigtImBackoff() {
        var wache = CockpitVerbindungsWache()
        _ = wache.schritt(lage(.fehler), jetzt: nach(0))
        #expect(wache.schritt(lage(.fehler), jetzt: nach(5)) == .neuVerbinden(versuch: 1, grund: "sync-fehler"))
        #expect(wache.schritt(lage(.laeuft, seit: 10, gesendet: 11), jetzt: nach(15)) == .gesundet(versuche: 1))
        let tot = lage(.laeuft, seit: 10, sendefehler: 3, ersterFehler: 100)
        // The pause runs from the last attempt: 30 s were over long ago.
        #expect(wache.schritt(tot, jetzt: nach(200)) == .neuVerbinden(versuch: 2, grund: "herzschlag-tot"))
        #expect(wache.schritt(lage(.laeuft, seit: 205, gesendet: 206), jetzt: nach(210)) == .gesundet(versuche: 2))
        #expect(wache.schritt(tot, jetzt: nach(300)) == .warten(grund: "herzschlag-tot", nochSekunden: 200))
        #expect(wache.schritt(tot, jetzt: nach(500)) == .neuVerbinden(versuch: 3, grund: "herzschlag-tot"))
    }

    @Test func stabileVerbindungSetztDasBackoffZurueck() {
        var wache = CockpitVerbindungsWache()
        _ = wache.schritt(lage(.fehler), jetzt: nach(0))
        _ = wache.schritt(lage(.fehler), jetzt: nach(5))
        #expect(wache.schritt(lage(.laeuft, seit: 10, gesendet: 11), jetzt: nach(15)) == .gesundet(versuche: 1))
        #expect(wache.schritt(lage(.laeuft, seit: 10), jetzt: nach(614)) == .nichts)
        #expect(wache.versuche == 1)
        #expect(wache.schritt(lage(.laeuft, seit: 10), jetzt: nach(615)) == .nichts)
        #expect(wache.versuche == 0)
        #expect(wache.schritt(lage(.fehler, seit: 700), jetzt: nach(700)) == .warten(grund: "sync-fehler", nochSekunden: 5))
    }

    @Test func einSyncDerNachDemNeuverbindenNichtStartetWirdErneutVersucht() {
        var wache = CockpitVerbindungsWache()
        _ = wache.schritt(lage(.fehler), jetzt: nach(0))
        _ = wache.schritt(lage(.fehler), jetzt: nach(5))
        #expect(wache.schritt(lage(.startet, seit: 5), jetzt: nach(65)) == .nichts)
        #expect(wache.schritt(lage(.startet, seit: 5), jetzt: nach(66)) == .neuVerbinden(versuch: 2, grund: "sync-startet-nicht"))
    }

    /// A connection that comes back on its own (offline mode) recovers without a reconnect and starts the backoff anew.
    @Test func erholungOhneVersuchSetztDasBackoffZurueck() {
        var wache = CockpitVerbindungsWache()
        #expect(wache.schritt(lage(.getrennt), jetzt: nach(121)) == .warten(grund: "sync-getrennt", nochSekunden: 5))
        #expect(wache.schritt(lage(.laeuft, seit: 122), jetzt: nach(123)) == .nichts)
        #expect(wache.schritt(lage(.laeuft, seit: 122), jetzt: nach(182)) == .gesundet(versuche: 0))
        #expect(wache.schritt(lage(.fehler, seit: 200), jetzt: nach(200)) == .warten(grund: "sync-fehler", nochSekunden: 5))
        #expect(wache.schritt(lage(.fehler, seit: 200), jetzt: nach(205)) == .neuVerbinden(versuch: 1, grund: "sync-fehler"))
    }

    /// Review 20.11.: hours of sleep are neither a stable connection nor a pause of the backoff.
    @Test func zeitsprungVerschiebtDieZeitenDerWache() {
        var wache = CockpitVerbindungsWache()
        _ = wache.schritt(lage(.fehler), jetzt: nach(0))
        _ = wache.schritt(lage(.fehler), jetzt: nach(5))
        #expect(wache.schritt(lage(.laeuft, seit: 10, gesendet: 11), jetzt: nach(15)) == .gesundet(versuche: 1))
        wache.zeitsprung(um: 3_600)
        // Without the shift, 3 600 s after the recovery would count as stable and reset the backoff.
        #expect(wache.schritt(lage(.laeuft, seit: 3_610), jetzt: nach(3_700)) == .nichts)
        #expect(wache.versuche == 1)
        #expect(wache.schritt(lage(.laeuft, seit: 3_610), jetzt: nach(4_215)) == .nichts)
        #expect(wache.versuche == 0)
    }

    @Test func gesundeVerbindungMeldetNichts() {
        var wache = CockpitVerbindungsWache()
        #expect(wache.schritt(lage(.laeuft), jetzt: nach(10)) == .nichts)
        #expect(wache.schritt(lage(.laeuft), jetzt: nach(3_600)) == .nichts)
        #expect(wache.schritt(lage(.startet), jetzt: nach(10)) == .nichts)
        #expect(wache == CockpitVerbindungsWache())
    }
}
