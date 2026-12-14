import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

/// The Mac setup of package 2c with a fake service socket and a fake user client: the order of the steps and the
/// rules of review 2b (B1 pin comparison, B4 own emojis and own device). Invented IDs only.
@MainActor
@Suite("Cockpit-Chat 2c: Einrichtung am Mac")
struct CockpitEinrichtungTests {
    nonisolated static let eigene = ["🐶 Hund", "🔑 Schlüssel", "🎸 Gitarre", "⚓ Anker", "🌵 Kaktus", "🚀 Rakete", "🍄 Pilz"]

    private func aufbau(_ dienst: FakeDienst = FakeDienst(), konto: FakeKonto = FakeKonto())
        -> (CockpitEinrichtung, FakeDienst, FakeKonto) {
        let kanal: CockpitDienstKanal = { request in await dienst.antworte(request) }
        return (CockpitEinrichtung(kanal: kanal, konto: konto, schalter: FakeSchalter(), ablage: Self.ablage()),
                dienst, konto)
    }

    /// A fresh store in a temporary directory; `ort` reopens the same file (an app restart).
    static func ablage(_ ort: (URL, MemorySecretStorage)? = nil) -> CockpitStore {
        let ort = ort ?? (FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-einrichtung-\(UUID().uuidString)"),
                          MemorySecretStorage())
        return CockpitStore(paths: CockpitPaths(directory: ort.0), secrets: ort.1)
    }

    private func bisGekoppelt(_ einrichtung: CockpitEinrichtung) async {
        await einrichtung.aktualisieren()
        await einrichtung.anmelden(server: "https://labor.invalid", dienstkonto: "pling-cockpit", startpasswort: "einmal")
        await einrichtung.koppeln()
        await einrichtung.bestaetigen()
    }

    @Test("Ganzer Weg: anmelden, eigene Emojis bestätigen, Geräte, Übernahme mit dem gelernten Dienstgerät")
    func wholeSetup() async throws {
        let (einrichtung, dienst, konto) = aufbau()
        await einrichtung.aktualisieren()
        #expect(einrichtung.schritt == .anmelden)
        await einrichtung.anmelden(server: "https://labor.invalid", dienstkonto: "pling-cockpit", startpasswort: "einmal")
        #expect(einrichtung.fehler == nil)
        #expect(konto.beigetreten == [FakeDienst.raum])
        #expect(einrichtung.schritt == .koppeln)
        #expect(einrichtung.koppelnMoeglich)
        await einrichtung.koppeln()
        #expect(einrichtung.schritt == .emojis)
        #expect(einrichtung.eigeneEmojis == Self.eigene)
        await einrichtung.bestaetigen()
        #expect(einrichtung.fehler == nil)
        #expect(konto.erneuert == [FakeDienst.raum])
        #expect(einrichtung.schritt == .geraete)
        #expect(einrichtung.geraete.map(\.deviceID) == [FakeKonto.geraet])
        #expect(einrichtung.geraetHinzufuegen(id: "IPHONE", schluessel: "schluessel-iphone"))
        #expect(!einrichtung.geraetHinzufuegen(id: "IPHONE", schluessel: "doppelt"))
        einrichtung.geraetEntfernen(FakeKonto.geraet)
        #expect(einrichtung.geraete.count == 2)
        await einrichtung.uebernehmen()
        #expect(einrichtung.fehler == nil)
        #expect(einrichtung.schritt == .fertig)
        let registrierung = try #require(konto.registriert.first)
        #expect(registrierung.roomID == FakeDienst.raum)
        #expect(registrierung.servicePin.deviceID == FakeDienst.dienstPin.deviceID)
        #expect(await dienst.pins.map(\.deviceID) == [FakeKonto.geraet, "IPHONE"])
    }

    @Test("Eigene bestätigte Geräte werden ohne weiteren Schritt eingetragen und übernommen")
    func ownConfirmedDevicesAreTakenOverAutomatically() async throws {
        let (einrichtung, dienst, konto) = aufbau()
        konto.eigeneGeraete = [CockpitGeraetVorschlag(deviceID: "IPHONE", name: "iPhone", curve25519Key: "k-iphone"),
                               CockpitGeraetVorschlag(deviceID: FakeKonto.geraet, name: nil, curve25519Key: "k-mac")]
        await bisGekoppelt(einrichtung)
        await einrichtung.eigeneGeraeteEintragen()
        #expect(einrichtung.fehler == nil)
        #expect(einrichtung.schritt == .fertig)
        #expect(einrichtung.geraete.map(\.deviceID) == [FakeKonto.geraet, "IPHONE"])
        #expect(await dienst.pins.map(\.deviceID) == [FakeKonto.geraet, "IPHONE"])
        #expect(konto.registriert.count == 1)
        await einrichtung.eigeneGeraeteEintragen()
        #expect(konto.registriert.count == 1)
    }

    @Test("Später bestätigtes iPhone darf antworten, ohne Neuregistrierung oder Austausch eines Pins")
    func addPhoneAfterSetup() async throws {
        let (setup, service, account) = aufbau()
        await bisGekoppelt(setup)
        await setup.uebernehmen()
        account.eigeneGeraete = [.init(deviceID: "PHONE", name: nil, curve25519Key: "phone-key")]
        await service.verifyRoom()
        await setup.aktualisieren()
        account.cockpitProblem = CockpitTransportCheck.changed
        await setup.eigeneGeraeteEintragen()
        #expect(await service.pins.count == 1)
        account.cockpitProblem = nil
        await setup.eigeneGeraeteEintragen()
        await setup.eigeneGeraeteEintragen()
        #expect(await service.pins.map(\.deviceID) == [FakeKonto.geraet, "PHONE"])
        #expect(account.registriert.count == 1)
        let request = try #require(await service.anfragen.last)
        var status = try #require(setup.status)
        #expect(request.matchesCoupling(status))
        status.ownerVerified = false
        #expect(!request.matchesCoupling(status))
        status.ownerVerified = true
        status.servicePin?.curve25519Key = "other"
        #expect(!request.matchesCoupling(status))
        let mac = try await account.cockpitOwnPin()
        #expect(request.addingSignedDevices(to: []) == nil)
        #expect(request.addingSignedDevices(to: [mac, .init(deviceID: "PHONE", curve25519Key: "old")]) == nil)
        #expect(request.addingSignedDevices(to: [mac, .init(deviceID: "PAD", curve25519Key: "pad")])?
            .map(\.deviceID) == [FakeKonto.geraet, "PAD", "PHONE"])
    }

    @Test("Ohne Kopplung wird nichts eingetragen und nichts übernommen")
    func ownDevicesWaitForTheCoupling() async {
        let (einrichtung, _, konto) = aufbau()
        konto.eigeneGeraete = [CockpitGeraetVorschlag(deviceID: "IPHONE", name: nil, curve25519Key: "k-iphone")]
        await einrichtung.aktualisieren()
        await einrichtung.eigeneGeraeteEintragen()
        #expect(!einrichtung.geraete.contains { $0.deviceID == "IPHONE" })
        #expect(konto.registriert.isEmpty)
    }

    @Test("Ein erneutes Lesen des Status behält schon eingetragene Geräte")
    func aStatusReadKeepsAddedDevices() async {
        let (einrichtung, _, konto) = aufbau()
        await bisGekoppelt(einrichtung)
        #expect(einrichtung.geraetHinzufuegen(id: "IPHONE", schluessel: "k-iphone"))
        await einrichtung.aktualisieren()
        #expect(einrichtung.geraete.map(\.deviceID) == [FakeKonto.geraet, "IPHONE"])
        #expect(konto.registriert.isEmpty)
    }

    @Test("B4: koppeln_start trägt die eigene Geräte-ID, bestätigt werden nur die eigenen Emojis")
    func ownDeviceAndOwnEmojis() async throws {
        // The service reports other emojis (a slipped-in device would): Pling must still send its own list.
        let dienst = FakeDienst(emojis: ["🐱 Katze"])
        let (einrichtung, _, _) = aufbau(dienst)
        await bisGekoppelt(einrichtung)
        let start = try #require(await dienst.anfragen.first { $0.op == .koppelnStart })
        #expect(start.deviceID == FakeKonto.geraet)
        let bestaetigt = try #require(await dienst.anfragen.first { $0.op == .koppelnBestaetigen })
        #expect(bestaetigt.emojis == Self.eigene)
        #expect(einrichtung.dienstGleich != true)
    }

    @Test("B1: meldet der Socket ein anderes Dienstgerät als bei der Anmeldung, wird nichts registriert")
    func changedServicePinIsNotRegistered() async {
        let (einrichtung, dienst, konto) = aufbau()
        await bisGekoppelt(einrichtung)
        #expect(einrichtung.schritt == .geraete)
        await dienst.wechsleGeraet(CockpitSocketPin(deviceID: "UNTERGESCHOBEN", curve25519Key: "fremd"))
        await einrichtung.uebernehmen()
        #expect(konto.registriert.isEmpty)
        #expect(einrichtung.fehler == CockpitEinrichtung.dienstGeraetGeaendert)
        #expect(einrichtung.schritt == .geraete)
    }

    @Test("Abbruch der Kopplung beendet die eigene SAS und lässt nichts bestätigen")
    func cancelEndsOwnSAS() async {
        let (einrichtung, dienst, konto) = aufbau()
        await einrichtung.aktualisieren()
        await einrichtung.anmelden(server: "https://labor.invalid", dienstkonto: "pling-cockpit", startpasswort: "einmal")
        await einrichtung.koppeln()
        await einrichtung.abbrechen()
        #expect(konto.sas?.abgebrochen == true)
        #expect(einrichtung.eigeneEmojis.isEmpty)
        #expect(einrichtung.schritt == .koppeln)
        await einrichtung.bestaetigen()
        #expect(await !dienst.anfragen.contains { $0.op == .koppelnBestaetigen })
    }
}

// MARK: - Fakes

actor FakeDienst {
    static let raum = "!cockpit:labor.invalid"
    static let dienst = "@pling-cockpit:labor.invalid"
    static let dienstPin = CockpitSocketPin(deviceID: "DIENSTGERAET", curve25519Key: "schluessel-dienst")
    static let dienstFingerabdruck = "fingerabdruck-dienst"

    private(set) var anfragen: [CockpitSocketRequest] = []
    private(set) var pins: [CockpitSocketPin] = []
    private var status = CockpitDienstStatus()
    private let emojis: [String]

    init(emojis: [String] = CockpitEinrichtungTests.eigene) { self.emojis = emojis }

    func verifyRoom() {
        status.ownerVerified = true
        status.roomUsable = true
    }

    func wechsleGeraet(_ pin: CockpitSocketPin) { status.servicePin = pin }
    /// #62: the service's own check refuses `koppeln_ohne_sas` with this sentence.
    private var ohneSASAblehnung: String?
    func lehneOhneSASAb(_ text: String?) { ohneSASAblehnung = text }
    /// #62: the service answers `koppeln_ohne_sas` with another device than the one it reported before.
    private var ohneSASWechsel: CockpitSocketPin?
    func wechsleBeiOhneSAS(_ pin: CockpitSocketPin?) { ohneSASWechsel = pin }
    /// A service from before #62 reports no fingerprint.
    func vergissFingerabdruck() { status.serviceEd25519Key = nil }
    /// The service's client is not running (start, restart): the status names no device.
    func vergissGeraet() { status.servicePin = nil }
    func meldeProblem(_ text: String?) { status.problem = text }

    func antworte(_ request: CockpitSocketRequest) -> CockpitSocketResponse {
        anfragen.append(request)
        switch request.op {
        case .status: break
        case .anmelden:
            status = CockpitDienstStatus(signedIn: true, serviceUserID: Self.dienst, owner: request.owner,
                                         roomID: Self.raum, servicePin: Self.dienstPin)
            status.serviceEd25519Key = Self.dienstFingerabdruck
        case .koppelnStart:
            guard let geraet = request.deviceID else { return .failure("Gerät fehlt") }
            status.couplingSteps = ["2026-11-10T09:07:00Z fenster_offen geraet=\(geraet)"]
        case .koppelnEmojis: return CockpitSocketResponse(ok: true, emojis: emojis)
        case .koppelnBestaetigen:
            guard request.emojis == emojis else { return .failure("Die Emojis stimmen nicht überein") }
            status.coupled = true
        case .koppelnOhneSAS:
            if let ohneSASAblehnung { return .failure(ohneSASAblehnung) }
            status.coupled = true
            if let ohneSASWechsel { status.servicePin = ohneSASWechsel }
        case .addSignedDevices:
            let current = pins.map { CockpitDevicePin(deviceID: $0.deviceID, curve25519Key: $0.curve25519Key) }
            guard request.matchesCoupling(status), let next = request.addingSignedDevices(to: current) else {
                return .failure("Abgleich abgelehnt")
            }
            pins = next.map { .init(deviceID: $0.deviceID, curve25519Key: $0.curve25519Key) }
            status.pins = pins.count
        case .pins:
            pins = request.pins ?? []
            status.pins = pins.count
        case .token: status.tokenSet = request.token?.isEmpty == false
        case .abmelden: status = CockpitDienstStatus()
        }
        return CockpitSocketResponse(ok: true, status: status)
    }
}

@MainActor
final class FakeKonto: CockpitEinrichtungsKonto {
    static let geraet = "PLINGMAC"
    var cockpitOwnerID: String? = "@nutzer:labor.invalid"
    var cockpitHomeserver: String? = "https://labor.invalid"
    var cockpitAcceptedRoomID: String?
    var cockpitAcceptedServicePin: CockpitDevicePin?
    var cockpitProblem: String?
    private(set) var beigetreten: [String] = []
    private(set) var erneuert: [String] = []
    private(set) var registriert: [CockpitRegistration] = []
    private(set) var sas: FakeEigeneSAS?
    /// The rooms Pling asked the SAS in: it must be the transport room (product 10.11.).
    private(set) var angefragtIn: [String] = []
    /// The request goes out, but no emojis ever come back (the service never saw it).
    var ohneEmojis = false
    /// The request itself fails (the transport room cannot become the service's DM).
    var anfrageScheitert = false
    var geraeteFehler: CockpitKopplungsFehler?
    var anfrageVerlauf: [String]?
    /// What the user's client says about the service's identity: verified once a SAS was approved. A test sets it
    /// back to stand for a reset of an identity.
    var dienstVerifiziert = false
    /// The user's other cross-signed devices as the account reads them from the server.
    var eigeneGeraete: [CockpitGeraetVorschlag] = []
    func cockpitOwnSignedDevices() async -> [CockpitGeraetVorschlag] { eigeneGeraete }

    func cockpitCheckOwnDevice() async throws {
        if let geraeteFehler { throw geraeteFehler }
    }
    func cockpitOwnPin() async throws -> CockpitDevicePin {
        CockpitDevicePin(deviceID: Self.geraet, curve25519Key: "schluessel-mac")
    }
    func cockpitJoinServiceRoom(_ roomID: String) async throws {
        if !beigetreten.contains(roomID) { beigetreten.append(roomID) }
    }
    func cockpitRequestVerification(of serviceUserID: String, in roomID: String) async throws -> any CockpitEigeneSAS {
        angefragtIn.append(roomID)
        if let anfrageVerlauf { throw CockpitKopplungsFehler(AnfrageScheitert(), verlauf: anfrageVerlauf) }
        if anfrageScheitert { throw AnfrageScheitert() }
        let sas = FakeEigeneSAS(liefertEmojis: !ohneEmojis) { [weak self] in await self?.merkeVerifiziert() }
        self.sas = sas
        return sas
    }
    func cockpitServiceVerified(_ serviceUserID: String) async -> Bool { dienstVerifiziert }
    /// #62: what the check of the service's device against the verified identity says, and what it was asked.
    var nachweis = CockpitGeraeteNachweis.Ergebnis.abgelehnt(.unklar)
    private(set) var geprueft: [CockpitGeraeteSchluessel] = []
    static let eigeneSchluessel = CockpitGeraeteSchluessel(deviceID: geraet, curve25519Key: "schluessel-mac",
                                                           ed25519Key: "fingerabdruck-mac")
    func cockpitOwnKeys() async throws -> CockpitGeraeteSchluessel { Self.eigeneSchluessel }
    func cockpitPruefeDienstgeraet(_ geraet: CockpitGeraeteSchluessel, von serviceUserID: String) async
        -> CockpitGeraeteNachweis.Ergebnis {
        geprueft.append(geraet)
        return nachweis
    }
    private func merkeVerifiziert() { dienstVerifiziert = true }
    struct AnfrageScheitert: LocalizedError {
        var errorDescription: String? { "Der Cockpit-Raum lässt sich nicht festlegen." }
    }
    func cockpitRenewRoomKey(_ roomID: String) async throws { erneuert.append(roomID) }
    func registerCockpit(_ registration: CockpitRegistration) async throws {
        registriert.append(registration)
        cockpitAcceptedRoomID = registration.roomID
        cockpitAcceptedServicePin = registration.servicePin
    }
    func adoptCockpitRegistration() async { cockpitProblem = nil }
}

final class FakeEigeneSAS: CockpitEigeneSAS, @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private let bestaetigt: @Sendable () async -> Void
    private let liefertEmojis: Bool
    var abgebrochen: Bool { lock.withLock { cancelled } }
    var verlauf: [String] { ["2026-11-10T09:07:01Z raum_direkt", "2026-11-10T09:07:01Z angefragt"] }

    init(liefertEmojis: Bool = true, bestaetigt: @escaping @Sendable () async -> Void = {}) {
        self.liefertEmojis = liefertEmojis
        self.bestaetigt = bestaetigt
    }

    func emojis(timeout: Duration) async -> [String]? { liefertEmojis ? CockpitEinrichtungTests.eigene : nil }
    func approve() async throws { await bestaetigt() }
    func cancel() async { lock.withLock { cancelled = true } }
    func finished(timeout: Duration) async -> Bool { !abgebrochen }
}

@MainActor
final class FakeSchalter: CockpitDienstSchalter {
    var isOn = true
    var needsApproval = false
    func turnOn() throws { isOn = true }
    func turnOff() async throws { isOn = false }
}
