import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

/// Review C2: the service device confirmed in the coupling lives in the app's sealed store, survives a restart and is
/// replaced only by a confirmed new coupling ("Neu koppeln"). Invented IDs only.
@MainActor
@Suite("Cockpit-Chat C2: Kopplung dauerhaft, Neu koppeln")
struct CockpitKopplungDauerhaftTests {
    static let fremd = CockpitSocketPin(deviceID: "UNTERGESCHOBEN", curve25519Key: "fremd")
    static let neu = CockpitSocketPin(deviceID: "DIENSTGERAETNEU", curve25519Key: "schluessel-dienst-neu")

    @MainActor struct Aufbau {
        let dienst = FakeDienst()
        let konto = FakeKonto()
        let ort = (FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-c2-\(UUID().uuidString)"),
                   MemorySecretStorage())

        /// A new setup over the same store file: what a restart of the app sees.
        func einrichtung() -> (CockpitEinrichtung, CockpitStore) {
            let dienst = dienst
            let ablage = CockpitEinrichtungTests.ablage(ort)
            return (CockpitEinrichtung(kanal: { await dienst.antworte($0) }, konto: konto, schalter: FakeSchalter(),
                                       ablage: ablage), ablage)
        }

        /// The stored coupling as a fresh store reads it from the file (a store caches its first read).
        func gespeichert() async -> CockpitKopplungsStand? {
            await CockpitEinrichtungTests.ablage(ort).load().kopplung
        }
    }

    private func eingerichtet(_ aufbau: Aufbau) async -> CockpitEinrichtung {
        let (einrichtung, _) = aufbau.einrichtung()
        await einrichtung.aktualisieren()
        await einrichtung.anmelden(server: "https://labor.invalid", dienstkonto: "pling-cockpit", startpasswort: "einmal")
        await einrichtung.koppeln()
        await einrichtung.bestaetigen()
        await einrichtung.uebernehmen()
        return einrichtung
    }

    @Test("Der Pin der Kopplung übersteht den Neustart; ein anderes Dienstgerät wird danach nicht übernommen")
    func pinSurvivesRestart() async throws {
        let aufbau = Aufbau()
        let (erste, _) = aufbau.einrichtung()
        await erste.aktualisieren()
        await erste.anmelden(server: "https://labor.invalid", dienstkonto: "pling-cockpit", startpasswort: "einmal")
        await erste.koppeln()
        await erste.bestaetigen()
        #expect(erste.schritt == .geraete)
        // Restart before "Übernehmen"; meanwhile the socket reports another service device.
        await aufbau.dienst.wechsleGeraet(Self.fremd)
        let (zweite, _) = aufbau.einrichtung()
        let gespeichert = try #require(await aufbau.gespeichert())
        #expect(gespeichert.servicePin.deviceID == FakeDienst.dienstPin.deviceID)
        #expect(gespeichert.servicePin.curve25519Key == FakeDienst.dienstPin.curve25519Key)
        #expect(!gespeichert.uebernommen)
        await zweite.aktualisieren()
        await zweite.uebernehmen()
        #expect(aufbau.konto.registriert.isEmpty)
        #expect(zweite.fehler == CockpitEinrichtung.dienstGeraetGeaendert)
    }

    @Test("Lässt sich die Kopplung nicht sichern, bleibt nichts zum Übernehmen und die SAS ist zu")
    func unsavedCouplingIsNeverTakenOver() async throws {
        // The store's folder sits below a regular file, so every write fails.
        let datei = FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-c2-datei-\(UUID().uuidString)")
        try Data("x".utf8).write(to: datei)
        defer { try? FileManager.default.removeItem(at: datei) }
        let dienst = FakeDienst()
        let konto = FakeKonto()
        let ablage = CockpitEinrichtungTests.ablage((datei.appendingPathComponent("ablage"), MemorySecretStorage()))
        let einrichtung = CockpitEinrichtung(kanal: { await dienst.antworte($0) }, konto: konto, schalter: FakeSchalter(),
                                             ablage: ablage)
        await einrichtung.aktualisieren()
        await einrichtung.anmelden(server: "https://labor.invalid", dienstkonto: "pling-cockpit", startpasswort: "einmal")
        await einrichtung.koppeln()
        await einrichtung.bestaetigen()
        #expect(einrichtung.fehler == "Die Kopplung ließ sich nicht sichern.")
        #expect(einrichtung.eigeneEmojis.isEmpty)
        // #39: the SAS itself went through, so Pling holds the service as verified and no further coupling can
        // start; the page has to know that instead of asking for one.
        #expect(!einrichtung.koppelnMoeglich)
        #expect(await ablage.load().kopplung == nil)
        await einrichtung.uebernehmen()
        #expect(konto.registriert.isEmpty)
        // Read again, the setup stands at the coupling without an offer, not at devices it could never take over.
        await einrichtung.aktualisieren()
        #expect(einrichtung.schritt == .koppeln)
        #expect(!einrichtung.koppelnMoeglich)
    }

    @Test("Nach dem Neustart ist die Einrichtung fertig, mit derselben Kopplung und sichtbarem „Neu koppeln“-Weg")
    func restartStaysFinished() async throws {
        let aufbau = Aufbau()
        let erste = await eingerichtet(aufbau)
        #expect(erste.schritt == .fertig)
        let registriert = try #require(aufbau.konto.registriert.last)
        let (zweite, _) = aufbau.einrichtung()
        await zweite.aktualisieren()
        #expect(zweite.schritt == .fertig)
        #expect(!zweite.dienstGeraetAbweichend)
        let gespeichert = try #require(await aufbau.gespeichert())
        #expect(gespeichert.uebernommen)
        #expect(gespeichert.servicePin.deviceID == registriert.servicePin.deviceID)
        // A service device that changed behind the stored coupling is shown, never taken over silently.
        await aufbau.dienst.wechsleGeraet(Self.fremd)
        await zweite.aktualisieren()
        #expect(zweite.schritt == .fertig)
        #expect(zweite.dienstGeraetAbweichend)
        #expect(aufbau.konto.registriert.count == 1)
    }

    @Test("Neu koppeln mit Abbruch: die alte Kopplung gilt weiter")
    func recouplingCancelledKeepsOld() async throws {
        let aufbau = Aufbau()
        let einrichtung = await eingerichtet(aufbau)
        let vorher = try #require(await aufbau.gespeichert())
        await aufbau.dienst.wechsleGeraet(Self.neu)
        aufbau.konto.dienstVerifiziert = false
        await einrichtung.koppeln()
        #expect(einrichtung.schritt == .emojis)
        // A refresh during the SAS of a coupled service stays on the emojis.
        await einrichtung.aktualisieren()
        #expect(einrichtung.schritt == .emojis)
        await einrichtung.abbrechen()
        #expect(aufbau.konto.sas?.abgebrochen == true)
        #expect(await aufbau.gespeichert() == vorher)
        #expect(einrichtung.schritt == .fertig)
        #expect(einrichtung.dienstGeraetAbweichend)
        await einrichtung.bestaetigen()
        #expect(await aufbau.gespeichert() == vorher)
        #expect(aufbau.konto.registriert.count == 1)
    }

    @Test("Neu koppeln mit Bestätigung: der neue Pin gilt erst nach den Emojis, dann über „Übernehmen“")
    func recouplingConfirmedReplaces() async throws {
        let aufbau = Aufbau()
        let einrichtung = await eingerichtet(aufbau)
        await aufbau.dienst.wechsleGeraet(Self.neu)
        aufbau.konto.dienstVerifiziert = false
        await einrichtung.koppeln()
        #expect(await aufbau.gespeichert()?.passt(FakeDienst.dienstPin) == true)
        await einrichtung.bestaetigen()
        #expect(einrichtung.fehler == nil)
        let ersetzt = try #require(await aufbau.gespeichert())
        #expect(ersetzt.passt(Self.neu))
        #expect(!ersetzt.uebernommen)
        #expect(einrichtung.schritt == .geraete)
        await einrichtung.uebernehmen()
        #expect(einrichtung.schritt == .fertig)
        #expect(aufbau.konto.registriert.last?.servicePin.deviceID == Self.neu.deviceID)
        #expect(await aufbau.gespeichert()?.uebernommen == true)
    }

    @Test("Neu koppeln mit demselben Dienstgerät bleibt übernommen")
    func recouplingSameDeviceStaysTakenOver() async throws {
        let aufbau = Aufbau()
        let einrichtung = await eingerichtet(aufbau)
        aufbau.konto.dienstVerifiziert = false
        await einrichtung.koppeln()
        await einrichtung.bestaetigen()
        #expect(einrichtung.fehler == nil)
        #expect(einrichtung.schritt == .fertig)
        #expect(aufbau.konto.registriert.count == 1)
    }

    @Test("#39: Bei verifiziertem Dienst wird kein Koppeln angeboten und keines gestartet, nach dem Identitätswechsel wieder")
    func verifiedServiceOffersNoRecoupling() async throws {
        let aufbau = Aufbau()
        let einrichtung = await eingerichtet(aufbau)
        let vorher = try #require(await aufbau.gespeichert())
        #expect(einrichtung.schritt == .fertig)
        #expect(!einrichtung.koppelnMoeglich)
        // Asked for anyway (an old window, a race): nothing starts at the service and the coupling stays.
        let starts = await aufbau.dienst.anfragen.filter { $0.op == .koppelnStart }.count
        await einrichtung.koppeln()
        #expect(einrichtung.fehler == CockpitEinrichtung.koppelnNichtMoeglich)
        #expect(einrichtung.schritt == .fertig)
        #expect(aufbau.konto.sas?.abgebrochen != true)
        #expect(await aufbau.dienst.anfragen.filter { $0.op == .koppelnStart }.count == starts)
        #expect(await aufbau.gespeichert() == vorher)
        // After a restart the page still knows it.
        let (zweite, _) = aufbau.einrichtung()
        await zweite.aktualisieren()
        #expect(zweite.schritt == .fertig)
        #expect(!zweite.koppelnMoeglich)
        // An identity changed: Pling no longer holds the service as verified, and coupling is offered again.
        aufbau.konto.dienstVerifiziert = false
        await zweite.aktualisieren()
        #expect(zweite.koppelnMoeglich)
        await zweite.koppeln()
        #expect(zweite.fehler == nil)
        #expect(zweite.schritt == .emojis)
    }

    @Test("Wechselt das Dienstgerät während der SAS, wird nichts gespeichert")
    func deviceChangedDuringSAS() async throws {
        let aufbau = Aufbau()
        let einrichtung = await eingerichtet(aufbau)
        let vorher = try #require(await aufbau.gespeichert())
        aufbau.konto.dienstVerifiziert = false
        await einrichtung.koppeln()
        await aufbau.dienst.wechsleGeraet(Self.fremd)
        await einrichtung.bestaetigen()
        #expect(einrichtung.fehler == CockpitEinrichtung.dienstGeraetGeaendert)
        #expect(await aufbau.gespeichert() == vorher)
    }

    @Test("Eine Einrichtung von vor C2 übernimmt den registrierten Dienst als Kopplung, ein anderes Gerät nicht")
    func couplingFromBeforeC2IsCarriedOver() async throws {
        let aufbau = Aufbau()
        _ = await eingerichtet(aufbau)
        let registriert = try #require(aufbau.konto.registriert.last)
        let (_, ablage) = aufbau.einrichtung()
        await ablage.mutate { $0.kopplung = nil }
        let (zweite, _) = aufbau.einrichtung()
        await zweite.aktualisieren()
        #expect(zweite.schritt == .fertig)
        #expect(!zweite.dienstGeraetAbweichend)
        let gespeichert = try #require(await aufbau.gespeichert())
        #expect(gespeichert.uebernommen)
        #expect(gespeichert.servicePin.deviceID == registriert.servicePin.deviceID)
        #expect(gespeichert.servicePin.curve25519Key == registriert.servicePin.curve25519Key)

        // The service reports another device than the registered one: nothing is carried over, and the page warns
        // instead of showing a finished setup (#39).
        await ablage.mutate { $0.kopplung = nil }
        await aufbau.dienst.wechsleGeraet(Self.fremd)
        let (dritte, _) = aufbau.einrichtung()
        await dritte.aktualisieren()
        #expect(await aufbau.gespeichert() == nil)
        #expect(dritte.dienstGeraetAbweichend)
        #expect(dritte.schritt == .fertig)
        #expect(aufbau.konto.registriert.count == 1)
    }

    @Test("#39: Meldet der Dienst gerade kein Gerät, warnt eine Einrichtung von vor C2 nicht")
    func couplingFromBeforeC2WithoutDeviceDoesNotWarn() async throws {
        let aufbau = Aufbau()
        _ = await eingerichtet(aufbau)
        let (_, ablage) = aufbau.einrichtung()
        await ablage.mutate { $0.kopplung = nil }
        await aufbau.dienst.vergissGeraet()
        let (zweite, _) = aufbau.einrichtung()
        await zweite.aktualisieren()
        #expect(zweite.schritt == .fertig)
        #expect(!zweite.dienstGeraetAbweichend)
        #expect(await aufbau.gespeichert() == nil)
    }

    @Test("#39: Meldet der Dienst gerade kein Gerät, warnt auch eine gespeicherte Kopplung nicht")
    func storedCouplingWithoutDeviceDoesNotWarn() async {
        let aufbau = Aufbau()
        _ = await eingerichtet(aufbau)
        await aufbau.dienst.vergissGeraet()
        let (zweite, _) = aufbau.einrichtung()
        await zweite.aktualisieren()
        #expect(zweite.schritt == .fertig)
        #expect(!zweite.dienstGeraetAbweichend)
    }

    @Test("Abmelden löscht die gespeicherte Kopplung")
    func signOutForgets() async throws {
        let aufbau = Aufbau()
        let einrichtung = await eingerichtet(aufbau)
        await einrichtung.abmelden()
        #expect(await aufbau.gespeichert() == nil)
    }
}
