import Foundation
import MNAccess
import MNCockpit

/// Lab only: the Mac setup against an invented service, an invented account and an invented SAS. No socket, no
/// LaunchAgent, no Matrix client; every ID and emoji is made up. Never linked by an app.
@MainActor
public enum CockpitEinrichtungsLabor {
    public nonisolated static let emojis = ["🐶 Hund", "🔑 Schlüssel", "🎸 Gitarre", "⚓ Anker", "🌵 Kaktus", "🚀 Rakete", "🍄 Pilz"]

    /// A setup advanced to `variante`: anmelden, emojis, geraete, fertig (the service verified, so no new coupling
    /// is offered), geaendert, zurueckgesetzt (an identity changed: "Neu koppeln" is offered), neukoppeln (the emojis
    /// of a new coupling over a finished one), abweichend (the service reports another device than the stored
    /// coupling), alt-abweichend (a setup from before the stored coupling whose service reports another device than
    /// the registered one), fehler-forbidden, fehler-netzwerk, fehler-zeit (a refused sign-in, #46), or the service off.
    /// #62: ohne-emojis (a coupling is needed and the service is verified: the button without a SAS),
    /// ohne-emojis-abgelehnt (the click was refused, nothing coupled), ohne-emojis-danach (the click went through).
    public static func einrichtung(variante: String?) async -> CockpitEinrichtung {
        let dienst = LaborDienst()
        let konto = LaborKonto()
        let schalter = LaborSchalter(an: variante != "aus")
        let ablage = CockpitStore(paths: CockpitPaths(directory: CockpitDemo.scratch("einrichtung")),
                                  secrets: MNAccess.MemorySecretStorage())
        let einrichtung = CockpitEinrichtung(kanal: { try await dienst.kanal($0) }, konto: konto, schalter: schalter,
                                             ablage: ablage)
        await einrichtung.aktualisieren()
        if let fehler = variante.flatMap(LaborFehler.init(rawValue:)) {
            await dienst.scheitere(fehler)
            await scheitereAnmeldung(einrichtung)
            // The page reads the status when it appears, which clears an error; the lab picture shows the sign-in
            // failing once more after that read, while the page is open, as the user sees it. Ceiling: 5 s.
            let gelesen = await dienst.statusAnfragen
            Task { @MainActor in
                for _ in 0..<50 {
                    if await dienst.statusAnfragen > gelesen, !einrichtung.beschaeftigt { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                await scheitereAnmeldung(einrichtung)
            }
            return einrichtung
        }
        guard let variante, variante != "aus", variante != "anmelden" else { return einrichtung }
        await einrichtung.anmelden(server: "https://matrix.labor.invalid", dienstkonto: "pling-cockpit",
                                   startpasswort: "labor-einmal")
        if variante.hasPrefix("ohne-emojis") {
            // A new service device of an identity an earlier SAS verified: signed in, not coupled, no SAS possible.
            konto.dienstVerifiziert = true
            if variante == "ohne-emojis-abgelehnt" { konto.nachweis = .abgelehnt(.nichtSigniert) }
            await einrichtung.aktualisieren()
            guard variante != "ohne-emojis" else { return einrichtung }
            await einrichtung.koppelnOhneEmojis()
            // As with a failed sign-in: the page's first status read clears the error, the picture shows the click
            // refused once more while the page is open. Ceiling: 5 s.
            if variante == "ohne-emojis-abgelehnt" {
                let gelesen = await dienst.statusAnfragen
                Task { @MainActor in
                    for _ in 0..<50 {
                        if await dienst.statusAnfragen > gelesen, !einrichtung.beschaeftigt { break }
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    await einrichtung.koppelnOhneEmojis()
                }
            }
            return einrichtung
        }
        await einrichtung.koppeln()
        guard variante != "emojis" else { return einrichtung }
        await einrichtung.bestaetigen()
        einrichtung.geraetHinzufuegen(id: "LABORIPHONE", schluessel: "labor-iphone-schluessel")
        guard variante != "geraete" else { return einrichtung }
        await einrichtung.uebernehmen()
        switch variante {
        case "geaendert":
            konto.cockpitProblem = CockpitTransportCheck.changed
            await einrichtung.aktualisieren()
        case "zurueckgesetzt":
            konto.dienstVerifiziert = false
            await einrichtung.aktualisieren()
        case "neukoppeln":
            konto.dienstVerifiziert = false
            await einrichtung.koppeln()
        case "abweichend":
            await dienst.wechsleGeraet()
            await einrichtung.aktualisieren()
        case "alt-abweichend":
            await ablage.mutate { $0.kopplung = nil }
            await dienst.wechsleGeraet()
            await einrichtung.aktualisieren()
        default: break
        }
        return einrichtung
    }

    private static func scheitereAnmeldung(_ einrichtung: CockpitEinrichtung) async {
        await einrichtung.anmelden(server: "https://matrix.labor.invalid", dienstkonto: "pling-cockpit",
                                   startpasswort: "labor-einmal")
    }
}

/// A sign-in that fails as the product saw it (#46): the SDK's text the service answers with, or a socket that stays
/// silent. Invented server and account; the texts follow the shape of the real ones.
enum LaborFehler: String {
    case forbidden = "fehler-forbidden"
    case netzwerk = "fehler-netzwerk"
    case zeit = "fehler-zeit"

    var antwort: String? {
        switch self {
        case .forbidden:
            #"MatrixRustSDK.ClientError.MatrixApi(kind: MatrixRustSDK.ErrorKind.forbidden, code: "M_FORBIDDEN", msg: "Wrong username or password.", details: nil)"#
        case .netzwerk:
            #"MatrixRustSDK.ClientError.Generic(msg: "error sending request for url (https://matrix.labor.invalid/_matrix/client/v3/login): client error (Connect): dns error: failed to lookup address information: nodename nor servname provided, or not known", details: nil)"#
        case .zeit: nil
        }
    }
}

/// The socket client's error when the service does not answer within its limit.
struct LaborStille: LocalizedError {
    var errorDescription: String? { "Keine Antwort vom Dienst." }
}

private actor LaborDienst {
    private var status = CockpitDienstStatus()
    private var fehler: LaborFehler?
    private(set) var statusAnfragen = 0

    func scheitere(_ fehler: LaborFehler) { self.fehler = fehler }

    func kanal(_ request: CockpitSocketRequest) throws -> CockpitSocketResponse {
        if request.op == .anmelden, let fehler {
            guard let text = fehler.antwort else { throw LaborStille() }
            return .failure(text)
        }
        return antworte(request)
    }

    func wechsleGeraet() {
        status.servicePin = CockpitSocketPin(deviceID: "LABORDIENSTNEU", curve25519Key: "labor-dienst-schluessel-neu")
        status.serviceEd25519Key = "labor-dienst-fingerabdruck-neu"
    }

    func antworte(_ request: CockpitSocketRequest) -> CockpitSocketResponse {
        switch request.op {
        case .status: statusAnfragen += 1
        case .anmelden:
            status = CockpitDienstStatus(signedIn: true, serviceUserID: "@pling-cockpit:labor.invalid",
                                         owner: request.owner, roomID: "!cockpit:labor.invalid",
                                         servicePin: CockpitSocketPin(deviceID: "LABORDIENST",
                                                                      curve25519Key: "labor-dienst-schluessel"))
            status.serviceEd25519Key = "labor-dienst-fingerabdruck"
        case .koppelnStart: break
        case .koppelnEmojis: return CockpitSocketResponse(ok: true, emojis: CockpitEinrichtungsLabor.emojis)
        case .koppelnBestaetigen, .koppelnOhneSAS: status.coupled = true
        case .addSignedDevices: break
        case .pins: status.pins = request.pins?.count ?? 0
        case .token: status.tokenSet = request.token?.isEmpty == false
        case .abmelden: status = CockpitDienstStatus()
        }
        return CockpitSocketResponse(ok: true, status: status)
    }
}

@MainActor
private final class LaborKonto: CockpitEinrichtungsKonto {
    var cockpitOwnerID: String? = "@nutzer:labor.invalid"
    var cockpitHomeserver: String? = "https://matrix.labor.invalid"
    var cockpitAcceptedRoomID: String?
    var cockpitAcceptedServicePin: CockpitDevicePin?
    var cockpitProblem: String?
    /// What the user's client says about the service's identity; a confirmed SAS verifies it.
    var dienstVerifiziert = false

    func cockpitCheckOwnDevice() async throws {} // The invented lab device is signed.

    func cockpitOwnPin() async throws -> CockpitDevicePin {
        CockpitDevicePin(deviceID: "LABORMAC", curve25519Key: "labor-mac-schluessel")
    }
    func cockpitJoinServiceRoom(_ roomID: String) async throws {}
    func cockpitRequestVerification(of serviceUserID: String, in roomID: String) async throws -> any CockpitEigeneSAS {
        LaborSAS { [weak self] in await self?.verifiziere() }
    }
    private func verifiziere() { dienstVerifiziert = true }
    func cockpitServiceVerified(_ serviceUserID: String) async -> Bool { dienstVerifiziert }
    /// What the check of the service's device says (#62); the invented device belongs to the invented identity.
    var nachweis = CockpitGeraeteNachweis.Ergebnis.belegt
    func cockpitOwnKeys() async throws -> CockpitGeraeteSchluessel {
        CockpitGeraeteSchluessel(deviceID: "LABORMAC", curve25519Key: "labor-mac-schluessel",
                                 ed25519Key: "labor-mac-fingerabdruck")
    }
    func cockpitPruefeDienstgeraet(_ geraet: CockpitGeraeteSchluessel, von serviceUserID: String) async
        -> CockpitGeraeteNachweis.Ergebnis { nachweis }
    func cockpitRenewRoomKey(_ roomID: String) async throws {}
    func registerCockpit(_ registration: CockpitRegistration) async throws {
        cockpitAcceptedRoomID = registration.roomID
        cockpitAcceptedServicePin = registration.servicePin
    }
    func adoptCockpitRegistration() async { cockpitProblem = nil }
}

private final class LaborSAS: CockpitEigeneSAS {
    private let bestaetigt: @Sendable () async -> Void
    init(bestaetigt: @escaping @Sendable () async -> Void) { self.bestaetigt = bestaetigt }

    func emojis(timeout: Duration) async -> [String]? { CockpitEinrichtungsLabor.emojis }
    func approve() async throws { await bestaetigt() }
    func cancel() async {}
    func finished(timeout: Duration) async -> Bool { true }
}

@MainActor
private final class LaborSchalter: CockpitDienstSchalter {
    var isOn: Bool
    let needsApproval = false
    init(an: Bool) { isOn = an }
    func turnOn() throws { isOn = true }
    func turnOff() async throws { isOn = false }
}
