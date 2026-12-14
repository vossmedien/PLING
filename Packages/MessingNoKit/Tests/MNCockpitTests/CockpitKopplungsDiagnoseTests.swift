import Foundation
import Testing
@testable import MNCockpit

/// Product 10.11.: Pling-Mac asked for the SAS and waited 60 s for emojis. The SDK sends a user verification into its
/// DM room with the service, which was not the transport room; the service never saw the request. These tests hold
/// the room rule and the neutral record that shows the next such case. Invented IDs only.
@MainActor
@Suite("Cockpit-Chat: Erstkopplung im Transportraum, Diagnose")
struct CockpitKopplungsDiagnoseTests {
    static let dienst = "@pling-cockpit:labor.invalid"
    static let raum = "!cockpit:labor.invalid"

    @Test("m.direct ohne Transportraum: der Raum wird der eine DM mit dem Dienst, alles andere bleibt")
    func transportRoomBecomesTheServiceDM() throws {
        let vorher: [String: Any] = ["@freund:labor.invalid": ["!a:labor.invalid"], "@x:labor.invalid": 3]
        let neu = try #require(CockpitDirektRaum.angepasst(vorher, dienst: Self.dienst, raum: Self.raum))
        #expect(neu[Self.dienst] as? [String] == [Self.raum])
        #expect(neu["@freund:labor.invalid"] as? [String] == ["!a:labor.invalid"])
        #expect(neu["@x:labor.invalid"] as? Int == 3)
    }

    @Test("Ein älterer DM mit dem Dienst und ein Eintrag bei einem anderen Nutzer weichen dem Transportraum")
    func olderServiceDMAndForeignEntryGive() throws {
        let vorher: [String: Any] = [Self.dienst: ["!alt:labor.invalid", Self.raum],
                                     "@freund:labor.invalid": [Self.raum, "!b:labor.invalid"],
                                     "@leer:labor.invalid": [Self.raum]]
        let neu = try #require(CockpitDirektRaum.angepasst(vorher, dienst: Self.dienst, raum: Self.raum))
        #expect(neu[Self.dienst] as? [String] == [Self.raum])
        #expect(neu["@freund:labor.invalid"] as? [String] == ["!b:labor.invalid"])
        #expect(neu["@leer:labor.invalid"] == nil)
    }

    @Test("Ist der Transportraum schon der eine DM, wird nichts geschrieben")
    func alreadyDirectWritesNothing() {
        let vorher: [String: Any] = [Self.dienst: [Self.raum], "@freund:labor.invalid": ["!a:labor.invalid"]]
        #expect(CockpitDirektRaum.angepasst(vorher, dienst: Self.dienst, raum: Self.raum) == nil)
    }

    @Test("m.direct roh: unlesbar oder unbekannt schreibt nichts, sonst genau der angepasste Inhalt")
    func rawAccountDataNeverDropsOtherDMs() {
        #expect(CockpitDirektRaum.ergebnis(roh: nil, dienst: Self.dienst, raum: Self.raum) == .unbekannt)
        #expect(CockpitDirektRaum.ergebnis(roh: "[1]", dienst: Self.dienst, raum: Self.raum) == .unbekannt)
        #expect(CockpitDirektRaum.ergebnis(roh: "kein json", dienst: Self.dienst, raum: Self.raum) == .unbekannt)
        #expect(CockpitDirektRaum.ergebnis(roh: #"{"\#(Self.dienst)":["\#(Self.raum)"]}"#, dienst: Self.dienst,
                                           raum: Self.raum) == .unveraendert)
        #expect(CockpitDirektRaum.ergebnis(roh: #"{"@freund:labor.invalid":["!a:labor.invalid"]}"#, dienst: Self.dienst,
                                           raum: Self.raum)
                == .neu(#"{"@freund:labor.invalid":["!a:labor.invalid"],"\#(Self.dienst)":["\#(Self.raum)"]}"#))
        #expect(CockpitDirektRaum.ergebnis(roh: "{}", dienst: Self.dienst, raum: Self.raum)
                == .neu(#"{"\#(Self.dienst)":["\#(Self.raum)"]}"#))
    }

    @Test("Verlauf: Schritt, Gerät, Zeit; fremde Zeichen im Gerät fallen weg, alte Zeilen auch")
    func recordIsNeutralAndBounded() {
        var verlauf = CockpitKopplungsVerlauf()
        let zeit = Date(timeIntervalSince1970: 1_794_301_620)
        verlauf.notiere(.anfrageFremdesGeraet, geraet: "ABC def\n🔑 schluessel=xyz", am: zeit)
        #expect(verlauf.zeilen == ["2026-11-10T09:07:00Z anfrage_abgelehnt_geraet geraet=ABCdefschluesselxyz"])
        for _ in 0..<(CockpitKopplungsVerlauf.grenze + 5) { verlauf.notiere(.sasLaeuft, am: zeit) }
        #expect(verlauf.zeilen.count == CockpitKopplungsVerlauf.grenze)
        #expect(verlauf.zeilen.allSatisfy { $0.hasSuffix("sas_laeuft") })
    }

    @Test("Pling fragt im Transportraum des Dienstes an")
    func requestNamesTransportRoom() async {
        let konto = FakeKonto()
        let dienst = FakeDienst()
        let einrichtung = CockpitEinrichtung(kanal: { await dienst.antworte($0) }, konto: konto,
                                             schalter: FakeSchalter(), ablage: CockpitEinrichtungTests.ablage())
        await einrichtung.aktualisieren()
        await einrichtung.anmelden(server: "https://labor.invalid", dienstkonto: "pling-cockpit", startpasswort: "einmal")
        await einrichtung.koppeln()
        #expect(konto.angefragtIn == [FakeDienst.raum])
        #expect(einrichtung.diagnose.isEmpty)
    }

    @Test("Keine Emojis: die Diagnose zeigt beide Seiten mit Schritt, Gerät und Zeit, ohne Inhalte")
    func noEmojisShowsBothSides() async {
        let konto = FakeKonto()
        konto.ohneEmojis = true
        let dienst = FakeDienst()
        let einrichtung = CockpitEinrichtung(kanal: { await dienst.antworte($0) }, konto: konto,
                                             schalter: FakeSchalter(), ablage: CockpitEinrichtungTests.ablage())
        await einrichtung.aktualisieren()
        await einrichtung.anmelden(server: "https://labor.invalid", dienstkonto: "pling-cockpit", startpasswort: "einmal")
        await einrichtung.koppeln()
        #expect(einrichtung.fehler == "Die Kopplung hat keine Emojis geliefert. Bitte erneut koppeln.")
        #expect(einrichtung.diagnose == [
            "Pling 2026-11-10T09:07:01Z raum_direkt", "Pling 2026-11-10T09:07:01Z angefragt",
            "Dienst 2026-11-10T09:07:00Z fenster_offen geraet=\(FakeKonto.geraet)", "Dienst nicht_entschluesselt=0",
        ])
        #expect(konto.sas?.abgebrochen == true)
        // The next attempt starts without the old record.
        konto.ohneEmojis = false
        await einrichtung.koppeln()
        #expect(einrichtung.schritt == .emojis)
        #expect(einrichtung.diagnose.isEmpty)
    }

    @Test("Fristen: vier Sync-Runden à 30 s je SAS-Schritt; nur die SAS-Aufrufe am Socket warten lange")
    func ceilingsCoverIdleSyncLoops() {
        let runde: Duration = .seconds(30)
        #expect(CockpitKopplungsFrist.emojis >= runde * 4)
        #expect(CockpitKopplungsFrist.abschluss >= runde * 4)
        #expect(CockpitKopplungsFrist.dienstSchritt >= runde * 4)
        // The service's window spans Pling's wait for the emojis and for the finish, with time left to compare.
        #expect(CockpitKopplungsFrist.dienstSchritt * 3 > CockpitKopplungsFrist.emojis + CockpitKopplungsFrist.abschluss)
        // `koppeln_bestaetigen`: the service's finish, then up to 60 s for the verified identity, then a restart.
        let bestaetigen = CockpitKopplungsFrist.dienstSchritt + .seconds(60) + runde
        #expect(Duration.seconds(CockpitKopplungsFrist.socket(.koppelnBestaetigen, standard: 90)) > bestaetigen)
        #expect(Duration.seconds(CockpitKopplungsFrist.socket(.koppelnEmojis, standard: 90)) > CockpitKopplungsFrist.dienstSchritt)
        for op in CockpitSocketOperation.allCases where op != .koppelnBestaetigen && op != .koppelnEmojis {
            #expect(CockpitKopplungsFrist.socket(op, standard: 90) == 90)
        }
    }

    @Test("Scheitert schon die Anfrage, nennt die Diagnose Plings Fehlschritt und die Seite des Dienstes")
    func failedRequestIsNamed() async {
        let konto = FakeKonto()
        konto.anfrageScheitert = true
        let dienst = FakeDienst()
        let einrichtung = CockpitEinrichtung(kanal: { await dienst.antworte($0) }, konto: konto,
                                             schalter: FakeSchalter(), ablage: CockpitEinrichtungTests.ablage())
        await einrichtung.aktualisieren()
        await einrichtung.anmelden(server: "https://labor.invalid", dienstkonto: "pling-cockpit", startpasswort: "einmal")
        await einrichtung.koppeln()
        #expect(einrichtung.fehler == "Der Cockpit-Raum lässt sich nicht festlegen.")
        #expect(einrichtung.diagnose.count == 3)
        #expect(einrichtung.diagnose.first?.hasPrefix("Pling ") == true)
        #expect(einrichtung.diagnose.first?.hasSuffix(" fehler_anfrage") == true)
        #expect(einrichtung.diagnose.dropFirst().first == "Dienst 2026-11-10T09:07:00Z fenster_offen geraet=\(FakeKonto.geraet)")
    }

    @Test("Unsigniertes oder unbekanntes Gerät: genauer Schritt und sofortige Meldung, kein Dienstfenster",
          arguments: [CockpitKopplungsVerlauf.Schritt.geraetNichtSigniert, .geraetUnbekannt])
    func deviceCheckPrecedesServiceWindow(_ schritt: CockpitKopplungsVerlauf.Schritt) async {
        let konto = FakeKonto()
        var verlauf = CockpitKopplungsVerlauf()
        verlauf.notiere(schritt)
        let text = "Dieses Gerät muss zuerst signiert werden."
        konto.geraeteFehler = CockpitKopplungsFehler(NSError(domain: "labor", code: 1,
                                                            userInfo: [NSLocalizedDescriptionKey: text]), verlauf: verlauf.zeilen)
        let dienst = FakeDienst()
        let einrichtung = CockpitEinrichtung(kanal: { await dienst.antworte($0) }, konto: konto,
                                             schalter: FakeSchalter(), ablage: CockpitEinrichtungTests.ablage())
        await einrichtung.anmelden(server: "https://labor.invalid", dienstkonto: "dienst", startpasswort: "einmal")
        await einrichtung.koppeln()
        #expect(einrichtung.fehler == text)
        #expect(einrichtung.diagnose.first?.hasSuffix(" " + schritt.rawValue) == true)
        #expect(await !dienst.anfragen.contains { $0.op == .koppelnStart })
        #expect(konto.angefragtIn.isEmpty)
    }

    @Test("Eine geworfene Anfrage trägt ihren genauen Verlauf bis in die Diagnose")
    func failedRequestKeepsRoomStep() async {
        let konto = FakeKonto()
        konto.anfrageVerlauf = ["2026-11-10T09:07:01Z raum_nicht_direkt"]
        let dienst = FakeDienst()
        let einrichtung = CockpitEinrichtung(kanal: { await dienst.antworte($0) }, konto: konto,
                                             schalter: FakeSchalter(), ablage: CockpitEinrichtungTests.ablage())
        await einrichtung.anmelden(server: "https://labor.invalid", dienstkonto: "dienst", startpasswort: "einmal")
        await einrichtung.koppeln()
        #expect(einrichtung.diagnose.first == "Pling 2026-11-10T09:07:01Z raum_nicht_direkt")
        #expect(!einrichtung.diagnose.contains { $0.contains("fehler_anfrage") })
    }

    @Test("Dienstproblem steht verständlich im Status und in der Diagnose, auch ohne Dienstgerät")
    func serviceProblemIsVisible() async {
        let dienst = FakeDienst()
        let einrichtung = CockpitEinrichtung(kanal: { await dienst.antworte($0) }, konto: FakeKonto(),
                                             schalter: FakeSchalter(), ablage: CockpitEinrichtungTests.ablage())
        await einrichtung.anmelden(server: "https://labor.invalid", dienstkonto: "dienst", startpasswort: "einmal")
        let problem = "Der Schlüssel des Dienstspeichers ist im Schlüsselbund gerade nicht lesbar; der Speicher bleibt unverändert."
        await dienst.vergissGeraet()
        await dienst.meldeProblem(problem)
        await einrichtung.aktualisieren()
        #expect(einrichtung.dienstProblem == problem)
        await einrichtung.koppeln()
        #expect(einrichtung.fehler == problem)
        #expect(einrichtung.diagnose.contains("Dienst " + problem))
        #expect(await !dienst.anfragen.contains { $0.op == .koppelnStart })
        await dienst.meldeProblem("ClientError(secret: hidden, user: @person:labor.invalid)")
        await einrichtung.aktualisieren()
        #expect(einrichtung.dienstProblem == CockpitFehlerMeldung.text(.unbekannt))
        #expect(einrichtung.dienstProblem?.contains("hidden") == false)
    }

    @Test("Ein früherer Dienstfehler blockiert einen neuen Kopplungsversuch mit laufendem Dienstgerät nicht")
    func transientServiceProblemAllowsRetry() async {
        let dienst = FakeDienst()
        let einrichtung = CockpitEinrichtung(kanal: { await dienst.antworte($0) }, konto: FakeKonto(),
                                             schalter: FakeSchalter(), ablage: CockpitEinrichtungTests.ablage())
        await einrichtung.anmelden(server: "https://labor.invalid", dienstkonto: "dienst", startpasswort: "einmal")
        await dienst.meldeProblem("Die Verifikation konnte gerade nicht vorbereitet werden.")
        await einrichtung.koppeln()
        #expect(einrichtung.fehler == nil)
        #expect(einrichtung.schritt == .emojis)
        #expect(await dienst.anfragen.contains { $0.op == .koppelnStart })
    }

    @Test("Ohne Angaben des Dienstes sagt die Diagnose das, statt nichts zu zeigen")
    func missingServiceStepsAreNamed() {
        #expect(CockpitEinrichtung.diagnose(pling: [], dienst: nil) == ["Dienst keine_schritte", "Dienst nicht_entschluesselt=-1"])
    }
}
