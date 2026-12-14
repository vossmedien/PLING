import Foundation
import OSLog
import Observation

/// One request to the Mac service over its checked socket (product: `CockpitSocketClient`, lab: a fake).
public typealias CockpitDienstKanal = @Sendable (CockpitSocketRequest) async throws -> CockpitSocketResponse

/// Pling's own end of the coupling SAS (product: `CockpitSAS` over the user's client).
public protocol CockpitEigeneSAS: AnyObject, Sendable {
    func emojis(timeout: Duration) async -> [String]?
    func approve() async throws
    func cancel() async
    /// True once the SAS finished within `timeout`.
    func finished(timeout: Duration) async -> Bool
    /// The neutral record of this SAS (`CockpitKopplungsVerlauf`): step, device, time.
    var verlauf: [String] { get }
}

public extension CockpitEigeneSAS {
    var verlauf: [String] { [] }
}

/// What the setup needs from the user's own Matrix client on this Mac (product: `InboxModel`).
@MainActor public protocol CockpitEinrichtungsKonto: AnyObject {
    var cockpitOwnerID: String? { get }
    var cockpitHomeserver: String? { get }
    /// The room this device took over as transport, or nil.
    var cockpitAcceptedRoomID: String? { get }
    /// The service device named by that registration; it carries the coupling of a setup from before C2 over.
    var cockpitAcceptedServicePin: CockpitDevicePin? { get }
    var cockpitProblem: String? { get }
    /// Checks the own device signature before opening the service's coupling window.
    func cockpitCheckOwnDevice() async throws
    /// This device: the pin the service needs to accept its orders.
    func cockpitOwnPin() async throws -> CockpitDevicePin
    /// Waits for the service's invitation and joins; a joined room is fine.
    func cockpitJoinServiceRoom(_ roomID: String) async throws
    /// Asks for the SAS in the transport room `roomID`: the SDK sends it into its DM with the service, so that DM has
    /// to be this room (`CockpitDirektRaum`).
    func cockpitRequestVerification(of serviceUserID: String, in roomID: String) async throws -> any CockpitEigeneSAS
    /// Whether this user holds the service's identity as verified. The SDK refuses to verify a verified user again
    /// (`requestUserVerification`: "User is already verified"), so no SAS can start while this is true (#39).
    func cockpitServiceVerified(_ serviceUserID: String) async -> Bool
    /// This device with both public keys; the service checks it before a coupling without emojis (#62).
    func cockpitOwnKeys() async throws -> CockpitGeraeteSchluessel
    /// #62: whether `geraet`, as the service names it over the socket, belongs to the service identity this user
    /// verified: identity still verified, keys fetched from the server now, chain checked (`CockpitGeraeteNachweis`).
    /// No default: a missing check must not compile into a passing one.
    func cockpitPruefeDienstgeraet(_ geraet: CockpitGeraeteSchluessel, von serviceUserID: String) async
        -> CockpitGeraeteNachweis.Ergebnis
    func cockpitRenewRoomKey(_ roomID: String) async throws
    func registerCockpit(_ registration: CockpitRegistration) async throws
    func adoptCockpitRegistration() async
    /// The other devices of the user that the account's self-signing key signed, i.e. that the user confirmed.
    /// They are offered with one click in step 3, so no device ID or key has to be typed.
    func cockpitOwnSignedDevices() async -> [CockpitGeraetVorschlag]
}

public extension CockpitEinrichtungsKonto {
    func cockpitOwnSignedDevices() async -> [CockpitGeraetVorschlag] { [] }
}

/// A confirmed device of the user that step 3 offers to allow. Public key material and the device's name only.
public struct CockpitGeraetVorschlag: Hashable, Sendable {
    public var deviceID: String
    public var name: String?
    public var curve25519Key: String

    public init(deviceID: String, name: String?, curve25519Key: String) {
        self.deviceID = deviceID
        self.name = name
        self.curve25519Key = curve25519Key
    }
}

/// Turns the service process on and off (product: the `SMAppService` LaunchAgent).
@MainActor public protocol CockpitDienstSchalter: AnyObject {
    var isOn: Bool { get }
    /// macOS still waits for the user's approval under Login Items.
    var needsApproval: Bool { get }
    func turnOn() throws
    func turnOff() async throws
}

/// The setup of the cockpit chat on the Mac (ARCHITEKTUR §1.2, §1.3, package 2c): service on, sign-in with the start
/// password, SAS coupling, device pins, take-over of the registration. The rules of review 2b live here, not in the
/// view: Pling shows and confirms only the emojis of its **own** SAS (B4), `koppeln_start` names this device (B4),
/// and the registration is written only when the service's pin from the socket still is the one confirmed in the
/// coupling (B1). That pin lives in the app's sealed `CockpitStore`, so a restart neither forgets nor re-learns it
/// from the socket (C2); a new coupling replaces it only after its SAS is confirmed. A coupling is offered and
/// started only while Pling does not hold the service as verified, because the SDK refuses any other (#39). While it
/// does and a coupling is needed, `koppelnOhneEmojis` stores one without a SAS, on the user's click and only with the
/// proof of `CockpitGeraeteNachweis` from both ends (#62).
@Observable
@MainActor
public final class CockpitEinrichtung {
    public enum Schritt: Equatable, Sendable {
        case dienstAus, anmelden, koppeln, emojis, geraete, fertig
    }

    public private(set) var schritt: Schritt = .dienstAus
    public private(set) var status: CockpitDienstStatus?
    /// The emojis of Pling's own SAS: the only ones shown and the only ones confirmed (B4).
    public private(set) var eigeneEmojis: [String] = []
    /// Whether the service's SAS reached the same emojis; only this result is shown, never the service's list.
    public private(set) var dienstGleich: Bool?
    /// The devices whose orders the service accepts; this Mac first and always.
    public private(set) var geraete: [CockpitDevicePin] = []
    public private(set) var eigenesGeraet: String?
    /// Confirmed devices of the user that are not allowed yet; step 3 offers each with one button.
    public var vorschlaege: [CockpitGeraetVorschlag] {
        bestaetigteGeraete.filter { v in v.deviceID != eigenesGeraet && !geraete.contains { $0.deviceID == v.deviceID } }
    }
    private var bestaetigteGeraete: [CockpitGeraetVorschlag] = []
    /// The failed step in plain words, the technical detail only to unfold (#46, `CockpitFehlerMeldung`).
    public private(set) var meldung: CockpitFehlerMeldung?
    public var fehler: String? { meldung?.text }
    public var fehlerDetail: String? { meldung?.detail }
    /// After a coupling that ended without success: the steps both ends reached, with device and time, and how many
    /// room events the service could not decrypt. No emoji, key or content (product 10.11.).
    public private(set) var diagnose: [String] = []
    public private(set) var beschaeftigt = false
    /// The socket reports another service device than the one of the stored coupling: only "Neu koppeln" helps.
    public private(set) var dienstGeraetAbweichend = false
    /// A SAS can start: Pling does not hold the service's identity as verified. While it does, the SDK refuses the
    /// request, so the page offers no coupling button and says when one becomes possible (#39).
    public private(set) var koppelnMoeglich = true
    /// #62: a coupling is needed (step "Koppeln", or another service device than the stored one) and no SAS can
    /// start because the service is verified. Only then the page offers "Ohne Emojis koppeln".
    public var ohneEmojisMoeglich: Bool {
        !koppelnMoeglich && status?.signedIn == true && sas == nil && (schritt == .koppeln || dienstGeraetAbweichend)
    }

    private let kanal: CockpitDienstKanal
    private let konto: any CockpitEinrichtungsKonto
    private let schalter: any CockpitDienstSchalter
    /// The app's store (the same actor as the chat's mirror); it keeps the confirmed coupling (C2).
    private let ablage: CockpitStore
    private var sas: (any CockpitEigeneSAS)?
    /// The service device at the start of the open SAS. It becomes the stored coupling only once that SAS is
    /// confirmed; until then the stored coupling stays the one that counts.
    private var kandidat: CockpitSocketPin?

    public init(kanal: @escaping CockpitDienstKanal, konto: any CockpitEinrichtungsKonto,
                schalter: any CockpitDienstSchalter, ablage: CockpitStore) {
        self.kanal = kanal
        self.konto = konto
        self.schalter = schalter
        self.ablage = ablage
    }

    public var dienstBrauchtFreigabe: Bool { schalter.needsApproval }
    /// The account data names another coupling than the one this device took over (§1.4).
    public var aenderungWartet: Bool { konto.cockpitProblem == CockpitTransportCheck.changed }
    public var problem: String? { konto.cockpitProblem }
    /// Service problems use the same plain-language mapping and cleaning as failed setup steps (#46).
    public var dienstProblem: String? { status?.problem.map { CockpitFehlerMeldung.aus(roh: $0).text } }
    public var vorgeschlagenerServer: String { konto.cockpitHomeserver ?? "" }

    // MARK: - Steps

    /// Reads the service's status and picks the step; nothing is changed.
    public func aktualisieren() async {
        await ausfuehren { try await self.leseStatus() }
    }

    public func einschalten() async {
        await ausfuehren {
            try self.schalter.turnOn()
            // launchd starts the service; its socket appears a moment later. Ceiling: 10 s, once.
            for _ in 0..<20 {
                if (try? await self.frage(.init(op: .status))) != nil { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
            try await self.leseStatus()
        }
    }

    /// Step 1: the service signs in with the start password. The password lives only in this request.
    public func anmelden(server: String, dienstkonto: String, startpasswort: String) async {
        await ausfuehren(geheim: [startpasswort]) {
            guard let owner = self.konto.cockpitOwnerID else { throw Fehler("Pling ist nicht angemeldet.") }
            let antwort = try await self.frage(.init(op: .anmelden, homeserver: server.trimmed, user: dienstkonto.trimmed,
                                                     password: startpasswort, owner: owner))
            guard let roomID = antwort.status?.roomID else { throw Fehler("Der Dienst meldet keinen Raum.") }
            try await self.konto.cockpitJoinServiceRoom(roomID)
            try await self.leseStatus()
        }
    }

    /// Step 2, and "Neu koppeln" later: Pling asks for the user verification of the service account and shows its
    /// own emojis. A stored coupling stays valid until this SAS is confirmed.
    public func koppeln() async {
        diagnose = []
        await ausfuehren {
            do {
                guard let status = try await self.frage(.init(op: .status)).status, let roomID = status.roomID,
                      let service = status.serviceUserID else {
                    throw Fehler("Der Dienst ist nicht angemeldet.")
                }
                self.status = status
                guard let dienstPin = status.servicePin else {
                    if let problem = status.problem { throw DienstFehler(text: problem) }
                    throw Fehler("Der Dienst meldet kein Gerät.")
                }
                // #39: the SDK refuses to verify a verified user again. Asked for anyway (the state changed after the
                // page was drawn), nothing starts: the service would restart its client for a SAS that cannot come.
                self.koppelnMoeglich = await !self.konto.cockpitServiceVerified(service)
                guard self.koppelnMoeglich else { throw Fehler(Self.koppelnNichtMoeglich) }
                try await self.konto.cockpitCheckOwnDevice()
                let pin = try await self.konto.cockpitOwnPin()
                try await self.konto.cockpitJoinServiceRoom(roomID)
                // B4: the service answers only this device of Pling-Mac.
                _ = try await self.frage(.init(op: .koppelnStart, deviceID: pin.deviceID))
                let sas = try await self.konto.cockpitRequestVerification(of: service, in: roomID)
                self.sas = sas
                self.kandidat = dienstPin
                guard let emojis = await sas.emojis(timeout: CockpitKopplungsFrist.emojis), !emojis.isEmpty else {
                    await self.halteDiagnoseFest(pling: sas.verlauf)
                    await self.beendeSAS()
                    throw Fehler("Die Kopplung hat keine Emojis geliefert. Bitte erneut koppeln.")
                }
                self.eigeneEmojis = emojis
                self.dienstGleich = nil
                self.schritt = .emojis
                Task { await self.vergleicheMitDienst() }
            } catch {
                if self.diagnose.isEmpty {
                    var fehlschlag = CockpitKopplungsVerlauf()
                    fehlschlag.notiere(.fehlerAnfrage)
                    await self.halteDiagnoseFest(pling: (error as? CockpitKopplungsFehler)?.verlauf ?? fehlschlag.zeilen)
                }
                throw error
            }
        }
    }

    /// Keeps what both ends reached before the SAS is closed; the service's lines come from its status.
    private func halteDiagnoseFest(pling: [String]) async {
        let dienst = (try? await frage(.init(op: .status)))?.status
        diagnose = Self.diagnose(pling: pling, dienst: dienst)
    }

    /// Pling's lines, then the service's, then the count of room events the service could not decrypt.
    public nonisolated static func diagnose(pling: [String], dienst: CockpitDienstStatus?) -> [String] {
        let dienstZeilen = dienst?.couplingSteps ?? []
        return pling.map { "Pling \($0)" }
            + (dienstZeilen.isEmpty ? ["Dienst keine_schritte"] : dienstZeilen.map { "Dienst \($0)" })
            + ["Dienst nicht_entschluesselt=\(dienst?.undecryptable ?? -1)"]
            + (dienst?.problem.map { ["Dienst \(CockpitFehlerMeldung.aus(roh: $0).text)"] } ?? [])
    }

    /// The service's list is read only to tell whether it arrived at the same emojis; it is never shown or sent.
    private func vergleicheMitDienst() async {
        guard let antwort = try? await frage(.init(op: .koppelnEmojis)), schritt == .emojis else { return }
        dienstGleich = antwort.emojis == eigeneEmojis
    }

    /// The user confirmed the emojis: Pling approves its SAS and sends exactly its own list (B4).
    public func bestaetigen() async {
        await ausfuehren {
            guard let sas = self.sas, !self.eigeneEmojis.isEmpty, let roomID = self.status?.roomID else {
                throw Fehler("Keine Kopplung offen.")
            }
            let antwort: CockpitSocketResponse
            do {
                try await sas.approve()
                antwort = try await self.frage(.init(op: .koppelnBestaetigen, emojis: self.eigeneEmojis))
            } catch {
                await self.halteDiagnoseFest(pling: sas.verlauf)
                await self.beendeSAS()
                throw error
            }
            guard antwort.status?.coupled == true, await sas.finished(timeout: CockpitKopplungsFrist.abschluss) else {
                await self.halteDiagnoseFest(pling: sas.verlauf)
                await self.beendeSAS()
                throw Fehler("Die Kopplung wurde nicht abgeschlossen.")
            }
            // C2: the confirmed SAS replaces the stored coupling, but only for the device it started with.
            guard let kandidat = self.kandidat, kandidat == antwort.status?.servicePin else {
                await self.beendeSAS()
                throw Fehler(Self.dienstGeraetGeaendert)
            }
            do {
                try await self.speichereKopplung(kandidat)
            } catch {
                await self.beendeSAS()
                throw error
            }
            self.sas = nil
            self.kandidat = nil
            self.eigeneEmojis = []
            self.dienstGleich = nil
            // §1.3 Nr. 4: keys from before the coupling keep "identity not verified"; Pling renews its own.
            try await self.konto.cockpitRenewRoomKey(roomID)
            try await self.leseStatus()
        }
    }

    public func abbrechen() async {
        await beendeSAS()
        await aktualisieren()
    }

    /// #62: the coupling without a SAS, for a service whose identity an earlier SAS verified. Pling checks the
    /// service's device first; refused, the service is not even asked. Then the service checks this user and this
    /// Mac the same way, and only its `coupled` answer for the checked device is stored. Every failure leaves the
    /// stored coupling and the registration as they were. After a reset of either identity both ends refuse.
    public func koppelnOhneEmojis() async {
        diagnose = []
        await ausfuehren {
            guard self.sas == nil else { throw Fehler("Eine Kopplung mit Emojis ist offen. Bestätige sie oder brich sie ab.") }
            guard let status = try await self.frage(.init(op: .status)).status, status.signedIn,
                  let roomID = status.roomID, let service = status.serviceUserID else {
                throw Fehler("Der Dienst ist nicht angemeldet.")
            }
            self.status = status
            guard let dienstPin = status.servicePin, let fingerabdruck = status.serviceEd25519Key else {
                if let problem = status.problem { throw DienstFehler(text: problem) }
                throw Fehler("Der Dienst meldet kein Gerät.")
            }
            do {
                try await self.konto.cockpitCheckOwnDevice()
                let ergebnis = await self.konto.cockpitPruefeDienstgeraet(
                    CockpitGeraeteSchluessel(deviceID: dienstPin.deviceID, curve25519Key: dienstPin.curve25519Key,
                                             ed25519Key: fingerabdruck), von: service)
                if case .abgelehnt(let grund) = ergebnis {
                    self.diagnose = ["Pling ohne_emojis_abgelehnt grund=\(grund.rawValue)"]
                    throw Fehler(CockpitGeraeteNachweis.text(grund, .dienstgeraet))
                }
                let eigenes = try await self.konto.cockpitOwnKeys()
                try await self.konto.cockpitJoinServiceRoom(roomID)
                let danach = try await self.frage(.init(op: .koppelnOhneSAS, deviceID: eigenes.deviceID,
                                                        curve25519Key: eigenes.curve25519Key,
                                                        ed25519Key: eigenes.ed25519Key)).status
                // Only the device that was checked: a service that changed it in between gets nothing stored.
                guard let danach, danach.coupled, danach.servicePin == dienstPin,
                      danach.serviceEd25519Key == fingerabdruck else {
                    throw Fehler(Self.dienstGeraetGeaendert)
                }
                try await self.speichereKopplung(dienstPin)
            } catch {
                // A refusal can mean the identity changed meanwhile: then the SAS is the way, and the page offers it.
                self.koppelnMoeglich = await !self.konto.cockpitServiceVerified(service)
                throw error
            }
            try await self.konto.cockpitRenewRoomKey(roomID)
            try await self.leseStatus()
        }
    }

    /// Closes an open SAS. One that ended after Pling's own part went through leaves the service verified, so the
    /// offer is read anew: the page must not ask for a coupling that cannot start (#39).
    private func beendeSAS() async {
        await sas?.cancel()
        sas = nil
        kandidat = nil
        eigeneEmojis = []
        dienstGleich = nil
        if let service = status?.serviceUserID { koppelnMoeglich = await !konto.cockpitServiceVerified(service) }
    }

    // MARK: - Devices

    /// Adds another device of the user, e.g. the iPhone with the ID and key its settings show. False when the entry
    /// is incomplete or already listed.
    @discardableResult
    public func geraetHinzufuegen(id: String, schluessel: String) -> Bool {
        let id = id.trimmed, key = schluessel.trimmed
        guard !id.isEmpty, !key.isEmpty, !geraete.contains(where: { $0.deviceID == id }) else { return false }
        geraete.append(CockpitDevicePin(deviceID: id, curve25519Key: key))
        return true
    }

    /// The user's own confirmed devices (cross-signed by their identity, e.g. the iPhone) may give orders without a
    /// further step: in the devices step they are added and taken over at once. A failed read adds nothing.
    public func eigeneGeraeteEintragen() async {
        if schritt == .fertig, fehler == nil, !dienstGeraetAbweichend, konto.cockpitProblem == nil,
           let status, let owner = konto.cockpitOwnerID, let room = konto.cockpitAcceptedRoomID,
           let service = status.serviceUserID, let pin = konto.cockpitAcceptedServicePin {
            await ausfuehren {
                let mac = try await self.konto.cockpitOwnPin()
                var request = CockpitSocketRequest(op: .addSignedDevices, owner: owner, deviceID: mac.deviceID,
                                                   curve25519Key: mac.curve25519Key)
                request.registration = .init(roomID: room, serviceUserID: service, servicePin: pin)
                guard request.matchesCoupling(status) else { return }
                let devices = await self.konto.cockpitOwnSignedDevices()
                guard !devices.isEmpty, self.konto.cockpitOwnerID == owner, self.konto.cockpitProblem == nil,
                      self.konto.cockpitAcceptedRoomID == room, let current = self.konto.cockpitAcceptedServicePin,
                      current.deviceID == pin.deviceID, current.curve25519Key == pin.curve25519Key,
                      self.schritt == .fertig else { return }
                request.pins = devices.map { .init(deviceID: $0.deviceID, curve25519Key: $0.curve25519Key) }
                self.status = try await self.frage(request).status
            }
            return
        }
        guard schritt == .geraete else { return }
        bestaetigteGeraete = await konto.cockpitOwnSignedDevices()
        let neu = vorschlaege
        Logger(subsystem: "org.example.pling", category: "cockpit").info(
            "geraeteangebot: eigenes \((self.eigenesGeraet ?? "-").prefix(4), privacy: .public), neu \(neu.map { String($0.deviceID.prefix(4)) }.joined(separator: ","), privacy: .public)")
        guard !neu.isEmpty else { return }
        neu.forEach { geraetHinzufuegen(id: $0.deviceID, schluessel: $0.curve25519Key) }
        await uebernehmen()
    }

    public func geraetEntfernen(_ id: String) {
        guard id != eigenesGeraet else { return }
        geraete.removeAll { $0.deviceID == id }
    }

    /// Step 3: pins to the service, then the take-over. B1: the registration names the service device of the stored
    /// coupling; if the socket now reports another one, or there is no stored coupling, nothing is registered.
    public func uebernehmen() async {
        await ausfuehren {
            let pins = self.geraete.map { CockpitSocketPin(deviceID: $0.deviceID, curve25519Key: $0.curve25519Key) }
            guard !pins.isEmpty else { throw Fehler("Mindestens dieser Mac muss Aufträge geben dürfen.") }
            _ = try await self.frage(.init(op: .pins, pins: pins))
            guard let aktuell = try await self.frage(.init(op: .status)).status, let roomID = aktuell.roomID,
                  let service = aktuell.serviceUserID, let pin = aktuell.servicePin, aktuell.coupled else {
                throw Fehler("Der Dienst ist nicht gekoppelt.")
            }
            guard let kopplung = await self.ablage.load().kopplung, kopplung.passt(pin) else {
                throw Fehler(Self.dienstGeraetGeaendert)
            }
            try await self.konto.registerCockpit(CockpitRegistration(
                roomID: roomID, serviceUserID: service, servicePin: kopplung.servicePin))
            await self.ablage.mutate { $0.kopplung?.uebernommen = true }
            self.status = aktuell
            self.dienstGeraetAbweichend = false
            self.schritt = .fertig
        }
    }

    /// Says what is needed, not that it can start: whether a coupling is possible is `koppelnMoeglich` (#39).
    public nonisolated static let dienstGeraetGeaendert =
        "Das Gerät des Dienstes ist nicht mehr das aus der Kopplung. Es wurde nichts übernommen; nötig ist eine neue Kopplung."
    /// Shown instead of a coupling button, and as the error of a coupling asked for anyway (#39). Signing the service
    /// out removes its recovery key, so the next sign-in gives the service account a new identity (§1.2).
    public nonisolated static let koppelnNichtMoeglich =
        "Pling führt das Dienstkonto als verifiziert, und eine geltende Verifizierung lässt sich nicht wiederholen. Koppeln ist erst wieder möglich, wenn sie nicht mehr gilt: nach einer neuen Einrichtung des Dienstes (ausschalten, dann mit einem neuen Startpasswort anmelden) oder nach dem Zurücksetzen deiner Identität."

    /// #62: shown with the button "Ohne Emojis koppeln".
    public nonisolated static let ohneEmojisHinweis =
        "Du hast das Dienstkonto schon mit Emojis bestätigt. Auf Klick prüft Pling, ob das Gerät des Dienstes zu diesem Konto gehört, und koppelt dann ohne neuen Vergleich."
    /// The way out when that check refuses: a new setup gives the service account a new identity, which is coupled
    /// with emojis again.
    public nonisolated static let ohneEmojisAusweg =
        "Lehnt Pling das ab: Dienst ausschalten, mit einem neuen Startpasswort neu anmelden und mit Emojis koppeln."

    /// The cockpit's control token goes to the service's keychain; it never comes back.
    public func tokenSetzen(_ token: String) async {
        await ausfuehren(geheim: [token, token.trimmed]) {
            _ = try await self.frage(.init(op: .token, token: token.trimmed))
            try await self.leseStatus()
        }
    }

    /// The user confirmed a changed coupling (§1.4); it still has to pass the inbox's check.
    public func aenderungBestaetigen() async {
        await ausfuehren {
            await self.konto.adoptCockpitRegistration()
            try await self.leseStatus()
        }
    }

    /// §1.2 "Abmelden": the service logs out and forgets everything, then the LaunchAgent is removed.
    public func abmelden() async {
        await ausfuehren {
            await self.beendeSAS()
            _ = try? await self.frage(.init(op: .abmelden))
            try await self.schalter.turnOff()
            await self.ablage.mutate { $0.kopplung = nil }
            self.status = nil
            self.geraete = []
            self.diagnose = []
            self.dienstGeraetAbweichend = false
            self.koppelnMoeglich = true
            self.schritt = .dienstAus
        }
    }

    // MARK: - Plumbing

    private struct Fehler: LocalizedError {
        let text: String
        init(_ text: String) { self.text = text }
        var errorDescription: String? { text }
    }

    /// The service's own text: mapped like any foreign error, since it can carry the SDK's (#46).
    private struct DienstFehler: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    private func frage(_ request: CockpitSocketRequest) async throws -> CockpitSocketResponse {
        let antwort = try await kanal(request)
        guard antwort.ok else { throw DienstFehler(text: antwort.error ?? "Der Dienst lehnt ab.") }
        return antwort
    }

    /// Runs one step; its error becomes a `meldung`. Pling's own sentences stay as they are; everything from the
    /// service, the socket or the SDK goes through `CockpitFehlerMeldung`, with `geheim` cut out (#46).
    private func ausfuehren(geheim: [String] = [], _ arbeit: @MainActor () async throws -> Void) async {
        guard !beschaeftigt else { return }
        beschaeftigt = true
        meldung = nil
        defer { beschaeftigt = false }
        do { try await arbeit() } catch let eigener as Fehler {
            meldung = CockpitFehlerMeldung(art: .hinweis, text: eigener.text)
        } catch {
            meldung = CockpitFehlerMeldung.aus(error, geheim: geheim)
        }
    }

    /// Writes the confirmed coupling. An unchanged device keeps its take-over; a new one waits for "Übernehmen".
    /// A failed write restores the old coupling in the store's cache, so "Übernehmen" never uses an unsaved pin.
    private func speichereKopplung(_ pin: CockpitSocketPin) async throws {
        let neu = CockpitDevicePin(deviceID: pin.deviceID, curve25519Key: pin.curve25519Key)
        let alt = await ablage.mutate { state -> CockpitKopplungsStand? in
            let alt = state.kopplung
            let bleibt = alt.map { $0.passt(pin) && $0.uebernommen } ?? false
            state.kopplung = CockpitKopplungsStand(servicePin: neu, uebernommen: bleibt)
            return alt
        }
        guard await ablage.health() == .ok, await ablage.load().kopplung?.passt(pin) == true else {
            await ablage.mutate { $0.kopplung = alt }
            throw Fehler("Die Kopplung ließ sich nicht sichern.")
        }
    }

    private func leseStatus() async throws {
        dienstGeraetAbweichend = false
        guard schalter.isOn else {
            status = nil
            schritt = .dienstAus
            return
        }
        let status = try await frage(.init(op: .status)).status
        self.status = status
        guard let status, status.signedIn else {
            schritt = .anmelden
            return
        }
        // An open SAS (also "Neu koppeln" of a coupled service) stays on the emojis.
        guard sas == nil else {
            schritt = .emojis
            return
        }
        if let service = status.serviceUserID { koppelnMoeglich = await !konto.cockpitServiceVerified(service) }
        guard status.coupled else {
            schritt = .koppeln
            return
        }
        var kopplung = await ablage.load().kopplung
        // A registration from before the stored coupling (C2) names the service device it took over; while the
        // service still reports that device, it becomes the stored, taken-over coupling (review #24).
        let alt = konto.cockpitAcceptedRoomID == status.roomID
            ? konto.cockpitAcceptedServicePin.map { CockpitKopplungsStand(servicePin: $0, uebernommen: true) } : nil
        if kopplung == nil, let alt, alt.passt(status.servicePin) {
            await ablage.mutate { if $0.kopplung == nil { $0.kopplung = alt } }
            kopplung = await ablage.load().kopplung
        }
        // The device the service has to report: the one of the stored coupling, else the one of that registration.
        // A setup from before C2 whose service reports another device carried nothing over and warns too (#39).
        // A service that names no device right now (its client is starting) has not changed its device.
        dienstGeraetAbweichend = status.servicePin.flatMap { pin in (kopplung ?? alt).map { !$0.passt(pin) } } ?? false
        // A changed registration waits on the last page for the user's confirmation (§1.4). A coupling confirmed but
        // not yet taken over goes to the devices; one from before the stored coupling (nil) counts as taken over.
        if (konto.cockpitAcceptedRoomID == status.roomID && kopplung?.uebernommen != false) || aenderungWartet {
            schritt = .fertig
            return
        }
        // The service is coupled, but Pling holds no coupling of its own to take over (its SAS went through and the
        // coupling was not saved): "Übernehmen" could never register anything. Only a coupling helps; that step shows
        // the button or says why there is none (#39).
        guard kopplung != nil else {
            schritt = .koppeln
            return
        }
        if !geraete.contains(where: { $0.deviceID == eigenesGeraet }) {
            // Inserted, not assigned: devices added while the pin was read stay in the list.
            let eigenes = try await konto.cockpitOwnPin()
            eigenesGeraet = eigenes.deviceID
            if !geraete.contains(where: { $0.deviceID == eigenes.deviceID }) { geraete.insert(eigenes, at: 0) }
        }
        schritt = .geraete
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
