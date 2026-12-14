import Foundation
import MatrixRustSDK
import MNCockpit

/// One SAS user verification between the Pling user and the service account (ARCHITEKTUR §1.3 Nr. 1). Both
/// ends sit on the same Mac: the service reports its emojis over the checked socket, Pling compares them with
/// its own, the user confirms once. Afterwards both identities are cross-signed by each other.
public final class CockpitSAS: SessionVerificationControllerDelegate, @unchecked Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case requested
        case accepted
        case started
        case emojis([String])
        case finished
        case cancelled
        case failed
    }

    private let controller: SessionVerificationController
    private let lock = NSLock()
    private var phase: Phase = .idle
    /// The service only answers a request from this user and this device of Pling-Mac, and only while the
    /// coupling window is open. A cancelled or failed SAS closes it at once.
    private var acceptFrom: (user: String, device: String)?
    private var isRequester = false
    /// Called once per end (cancel, failure, finish) outside the lock; the service's coupling window reacts at once (N1).
    private var onEnd: (@Sendable (Phase) -> Void)?
    /// Step, device and time of this SAS, nothing else; the service's status and Pling's failed coupling show it.
    private var steps = CockpitKopplungsVerlauf()

    public init(controller: SessionVerificationController) {
        self.controller = controller
        controller.setDelegate(delegate: self)
    }

    public var current: Phase { lock.withLock { phase } }

    /// The neutral record of this SAS (step, device, time); never an emoji, a key or a content.
    public var verlauf: [String] { lock.withLock { steps.zeilen } }

    private func note(_ step: CockpitKopplungsVerlauf.Schritt, device: String? = nil) {
        lock.withLock { steps.notiere(step, geraet: device) }
    }

    /// Hears every end of this SAS. The service's coupling closes its window and restores its coupled client on a
    /// cancel or failure without waiting for the next socket call (review 2b N1).
    public func onEnd(_ handler: (@Sendable (Phase) -> Void)?) { lock.withLock { onEnd = handler } }

    // MARK: - Pling (requesting side)

    /// Asks `user` for a user verification in the transport room `roomID`. The SDK refuses with "Unknown user
    /// identity" until it has the other side's identity, so it is fetched from the server first. Ceiling: 15 s, once
    /// per coupling. The SDK sends the request into its DM room with `user`, never into a room it is given, so the
    /// transport room is made that DM first (`CockpitDirektRaum`); without it the request would go to another room
    /// or a new DM the service never joins (product 10.11.).
    public func request(user: String, roomID: String, client: Client) async throws {
        do {
            let encryption = client.encryption()
            for _ in 0..<60 {
                if (try? await encryption.userIdentity(userId: user, fallbackToServer: true)) != nil { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            do {
                note(try await Self.direktRaum(client: client, user: user, roomID: roomID))
            } catch {
                note(.raumNichtDirekt)
                throw error
            }
            lock.withLock { isRequester = true }
            set(.requested)
            try await controller.requestUserVerification(userId: user)
            note(.angefragt)
        } catch {
            if verlauf.last?.hasSuffix(" raum_nicht_direkt") != true { note(.fehlerAnfrage) }
            throw CockpitKopplungsFehler(error, verlauf: verlauf)
        }
    }

    public enum RequestError: Error, LocalizedError, Equatable {
        case roomNotDirect
        case deviceNotSigned
        case deviceStateUnknown

        public var errorDescription: String? {
            switch self {
            case .roomNotDirect:
                "Der Cockpit-Raum lässt sich nicht als Direktchat mit dem Dienst festlegen; die Kopplung startet nicht."
            case .deviceNotSigned:
                "Dieses Gerät ist noch nicht mit deinem Konto signiert, deshalb kann der Cockpit-Dienst seine Nachrichten "
                    + "nicht entschlüsseln. Signiere es unter Einstellungen › Schlüssel und kopple danach erneut."
            case .deviceStateUnknown:
                "Pling weiß noch nicht, ob dieses Gerät mit deinem Konto signiert ist. Bitte kurz warten und erneut koppeln."
            }
        }
    }

    /// Called by setup before `koppeln_start`, so an unsigned or unknown device opens no service window.
    public static func pruefeGeraet(client: Client) async throws {
        var verlauf = CockpitKopplungsVerlauf()
        switch await geraeteZustand(client.encryption()) {
        case .verified: return
        case .unknown:
            verlauf.notiere(.geraetUnbekannt)
            throw CockpitKopplungsFehler(RequestError.deviceStateUnknown, verlauf: verlauf.zeilen)
        case .unverified:
            verlauf.notiere(.geraetNichtSigniert)
            throw CockpitKopplungsFehler(RequestError.deviceNotSigned, verlauf: verlauf.zeilen)
        }
    }

    /// Whether the own identity signed this device (`Encryption.verificationState`). The service decrypts only events
    /// of devices their owner cross-signed (`DecryptionSettings(.crossSigned)`, §1.3 Nr. 4): from any other device
    /// every event of the SAS stays undecryptable for it, and Pling waited for emojis that could not come (product
    /// 10.11., Build 1603: `nicht_entschluesselt=5`). Such a device also lacks the keys to sign the service. The state
    /// is `unknown` until the first sync fetched the own identity; still unknown after the ceiling it gets its own
    /// message, never "not signed". Ceiling: 15 s polling, once per coupling.
    static func geraeteZustand(_ encryption: Encryption) async -> VerificationState {
        for _ in 0..<60 where encryption.verificationState() == .unknown {
            try? await Task.sleep(for: .milliseconds(250))
        }
        return encryption.verificationState()
    }

    /// Makes the transport room the one DM with `user` in the account's `m.direct` and waits until the SDK picks it.
    /// Ceiling: the new account data comes back with the sync, 15 s polling, once per coupling. Public for the lab's
    /// replay of the request as it went before the device check.
    public static func direktRaum(client: Client, user: String, roomID: String) async throws -> CockpitKopplungsVerlauf.Schritt {
        guard let schritt = try await CockpitDirektRaum.festlegen(
            dienst: user, raum: roomID,
            frisch: {
                // The server's copy, never the store's; a failed read throws and nothing is written.
                let sitzung = try client.session()
                let anfrage = try CockpitDirektRaum.serverAnfrage(homeserver: sitzung.homeserverUrl,
                                                                  nutzer: sitzung.userId, token: sitzung.accessToken)
                let (daten, antwort) = try await URLSession.shared.data(for: anfrage)
                return try CockpitDirektRaum.serverInhalt(daten: daten,
                                                          status: (antwort as? HTTPURLResponse)?.statusCode ?? 0)
            },
            schreiben: { try await client.setAccountData(eventType: "m.direct", content: $0) },
            gewaehlt: { (try? client.getDmRoom(userId: user))??.id() == roomID }
        ) else { throw RequestError.roomNotDirect }
        return schritt
    }

    // MARK: - Service (answering side)

    public func allow(from user: String?, device: String? = nil) {
        lock.withLock {
            let war = acceptFrom != nil
            acceptFrom = user.flatMap { user in device.map { (user, $0) } }
            phase = .idle
            if let acceptFrom { steps.notiere(.fensterOffen, geraet: acceptFrom.device) }
            else if war { steps.notiere(.fensterZu) }
        }
    }

    /// True while a request would be answered.
    public var isOpen: Bool { lock.withLock { acceptFrom != nil } }

    // MARK: - Both

    /// Both sides call this once the verification finished. The SDK fixes the sender's trust of a room key when the
    /// key arrives; a key shared before the coupling (the in-room verification events, the service's first status)
    /// keeps "identity not verified" for good, and every later event of that key has the strict shield
    /// `unverifiedIdentity`, which the service and the mirror reject. A new key, shared after the verification,
    /// carries the verified identity (lab, 03.11.: order rejected with `unverifiedIdentity` until both rotated).
    public static func renewRoomKey(_ room: Room) async throws { try await room.discardRoomKey() }

    public func approve() async throws {
        try await controller.approveVerification()
        note(.bestaetigt)
    }
    public func decline() async { try? await controller.declineVerification() }
    public func cancel() async { try? await controller.cancelVerification() }

    /// Waits for a phase. Ceiling: polls every 100 ms; a pairing happens once, an event stream is not worth it.
    public func wait(timeout: Duration, until accept: @Sendable (Phase) -> Bool) async -> Phase {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            let now = current
            if accept(now) || now == .cancelled || now == .failed { return now }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return current
    }

    public func emojis(timeout: Duration = .seconds(60)) async -> [String]? {
        if case .emojis(let list) = await wait(timeout: timeout, until: { if case .emojis = $0 { true } else { false } }) {
            return list
        }
        return nil
    }

    private func set(_ next: Phase) { lock.withLock { phase = next } }

    // MARK: - SessionVerificationControllerDelegate

    public func didReceiveVerificationRequest(details: SessionVerificationRequestDetails) {
        let allowed = lock.withLock { acceptFrom }
        guard let allowed, details.senderProfile.userId == allowed.user, details.deviceId == allowed.device else {
            note(allowed == nil ? .anfrageOhneFenster
                 : details.senderProfile.userId != allowed?.user ? .anfrageFremderNutzer : .anfrageFremdesGeraet,
                 device: details.deviceId)
            Task { try? await controller.declineVerification() }
            return
        }
        note(.anfrageAngenommen, device: details.deviceId)
        set(.requested)
        Task {
            do {
                try await controller.acknowledgeVerificationRequest(senderId: details.senderProfile.userId,
                                                                    flowId: details.flowId)
                try await controller.acceptVerificationRequest()
                note(.bereitGesendet)
            } catch {
                note(.fehlerAnnehmen)
                end(.failed)
            }
        }
    }

    public func didAcceptVerificationRequest() {
        set(.accepted)
        // Only the requesting side starts SAS once the other end accepted; two starts would cancel each other.
        guard lock.withLock({ isRequester }) else { return }
        note(.gegenseiteBereit)
        Task {
            do { try await controller.startSasVerification() } catch {
                note(.fehlerSasStart)
                end(.failed)
            }
        }
    }

    public func didStartSasVerification() {
        if case .emojis = current { return }
        note(.sasLaeuft)
        set(.started)
    }

    public func didReceiveVerificationData(data: SessionVerificationData) {
        switch data {
        case .emojis(let list, _):
            note(.emojis)
            set(.emojis(list.map { "\($0.symbol()) \($0.description())" }))
        // Decimals are not compared: both ends speak emoji, a fallback would weaken the one check.
        case .decimals:
            note(.nurZahlen)
            end(.failed)
        }
    }

    public func didFail() { end(.failed) }
    public func didCancel() { end(.cancelled) }
    public func didFinish() { end(.finished) }

    /// Every end closes the window: no second request is answered after a cancel, a failure or the finish.
    private func end(_ phase: Phase) {
        let handler = lock.withLock { () -> (@Sendable (Phase) -> Void)? in
            self.phase = phase
            acceptFrom = nil
            steps.notiere(phase == .finished ? .fertig : phase == .cancelled ? .abgebrochen : .fehler)
            return onEnd
        }
        handler?(phase)
    }
}

/// Pling-Mac's own end of the coupling in the setup (package 2c); its emojis are the only ones shown and confirmed.
extension CockpitSAS: CockpitEigeneSAS {
    public func finished(timeout: Duration) async -> Bool {
        await wait(timeout: timeout) { $0 == .finished } == .finished
    }
}
