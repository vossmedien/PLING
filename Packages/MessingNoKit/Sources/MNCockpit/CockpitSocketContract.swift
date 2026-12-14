import Foundation

/// The local channel between Pling-Mac and the service (ARCHITEKTUR §1.2 "Kein Netzwerkport"). One JSON object per
/// line in each direction. It carries status, sign-in, coupling, device pins, the control token and sign-out,
/// **never an order**: orders only come through the encrypted room. `koppeln_ohne_sas` couples without a SAS while
/// both identities still hold each other as verified (#62, `CockpitGeraeteNachweis`).
public enum CockpitSocketOperation: String, Codable, Sendable, CaseIterable {
    case status
    case anmelden
    case koppelnStart = "koppeln_start"
    case koppelnEmojis = "koppeln_emojis"
    case koppelnBestaetigen = "koppeln_bestaetigen"
    case koppelnOhneSAS = "koppeln_ohne_sas"
    case pins
    case addSignedDevices = "add_signed_devices"
    case token
    case abmelden
}

public struct CockpitSocketPin: Codable, Equatable, Sendable {
    public var deviceID: String
    public var curve25519Key: String

    public init(deviceID: String, curve25519Key: String) {
        self.deviceID = deviceID
        self.curve25519Key = curve25519Key
    }

    private enum CodingKeys: String, CodingKey { case deviceID = "device_id", curve25519Key = "curve25519_key" } // gitleaks:allow (Codierschlüssel, kein Geheimnis)
}

public struct CockpitSocketRequest: Codable, Sendable {
    public var op: CockpitSocketOperation
    public var homeserver: String?
    /// The service account's user name or ID (`anmelden`).
    public var user: String?
    /// The one-time start password (`anmelden`). Lives only in this request; never stored, never logged.
    public var password: String?
    /// The Pling user the service serves and invites (`anmelden`).
    public var owner: String?
    /// The emojis Pling showed and the user confirmed (`koppeln_bestaetigen`).
    public var emojis: [String]?
    public var registration: CockpitRegistration?
    public var pins: [CockpitSocketPin]?
    public var token: String?
    /// The device of Pling-Mac that will ask for the SAS (`koppeln_start`); the service answers no other. In
    /// `koppeln_ohne_sas` the device the service checks against the owner's verified identity.
    public var deviceID: String?
    /// Both public keys of that device (`koppeln_ohne_sas`); the service compares them with the server's signed copy.
    public var curve25519Key: String?
    public var ed25519Key: String?

    public init(op: CockpitSocketOperation, homeserver: String? = nil, user: String? = nil, password: String? = nil,
                owner: String? = nil, emojis: [String]? = nil, pins: [CockpitSocketPin]? = nil, token: String? = nil,
                deviceID: String? = nil, curve25519Key: String? = nil, ed25519Key: String? = nil) {
        self.op = op
        self.deviceID = deviceID
        self.curve25519Key = curve25519Key
        self.ed25519Key = ed25519Key
        self.homeserver = homeserver
        self.user = user
        self.password = password
        self.owner = owner
        self.emojis = emojis
        self.pins = pins
        self.token = token
    }
}

/// What the service tells Pling-Mac. No token, no password, no recovery key ever comes back.
public struct CockpitDienstStatus: Codable, Equatable, Sendable {
    public var signedIn: Bool
    public var serviceUserID: String?
    public var owner: String?
    public var roomID: String?
    /// The service's own device: Pling-Mac pins it for the mirror (§1.3 Nr. 5).
    public var servicePin: CockpitSocketPin?
    /// The Ed25519 fingerprint of that device; a coupling without emojis compares it with the server's copy (#62).
    public var serviceEd25519Key: String?
    public var coupled: Bool
    public var pins: Int
    public var tokenSet: Bool
    public var coupling: String
    public var service: CockpitServiceState?
    public var cockpit: CockpitReachability?
    public var roomUsable: Bool?
    /// Whether the service holds the owner's identity as verified. False at a coupled service: the identity
    /// changed, every order is refused until a new coupling (§1.3 Nr. 3).
    public var ownerVerified: Bool?
    /// Room events the service could not decrypt since its start (a lost order; "Erneut senden" recovers it).
    public var undecryptable: Int
    /// Diagnostics: user events the transport received, events published, events held back, last publish error.
    public var received: Int?
    public var published: Int?
    public var held: Int?
    public var publishError: String?
    public var lastFacts: String?
    public var lastStage: String?
    /// The coupling's neutral record (`CockpitKopplungsVerlauf`): the open or last SAS's steps with device and time.
    public var couplingSteps: [String]?
    public var problem: String?

    public init(signedIn: Bool = false, serviceUserID: String? = nil, owner: String? = nil, roomID: String? = nil,
                servicePin: CockpitSocketPin? = nil, coupled: Bool = false, pins: Int = 0, tokenSet: Bool = false,
                coupling: String = "idle", service: CockpitServiceState? = nil, cockpit: CockpitReachability? = nil,
                roomUsable: Bool? = nil, undecryptable: Int = 0, problem: String? = nil) {
        self.signedIn = signedIn
        self.serviceUserID = serviceUserID
        self.owner = owner
        self.roomID = roomID
        self.servicePin = servicePin
        self.coupled = coupled
        self.pins = pins
        self.tokenSet = tokenSet
        self.coupling = coupling
        self.service = service
        self.cockpit = cockpit
        self.roomUsable = roomUsable
        self.undecryptable = undecryptable
        self.problem = problem
    }
}

public struct CockpitSocketResponse: Codable, Sendable {
    public var ok: Bool
    public var error: String?
    public var status: CockpitDienstStatus?
    public var emojis: [String]?

    public init(ok: Bool, error: String? = nil, status: CockpitDienstStatus? = nil, emojis: [String]? = nil) {
        self.ok = ok
        self.error = error
        self.status = status
        self.emojis = emojis
    }

    public static func failure(_ text: String) -> CockpitSocketResponse { CockpitSocketResponse(ok: false, error: text) }
}

extension CockpitSocketRequest {
    /// Only a still trusted Mac can extend its own existing setup. The app supplies fresh cross-signed
    /// devices. The service checks the binding again and never replaces an existing device or key.
    public func matchesCoupling(_ status: CockpitDienstStatus) -> Bool {
        guard op == .addSignedDevices, let registration, let owner, let pin = status.servicePin else { return false }
        return status.signedIn && status.coupled && status.ownerVerified == true && status.roomUsable == true
            && status.owner == owner && status.roomID == registration.roomID
            && status.serviceUserID == registration.serviceUserID && pin.deviceID == registration.servicePin.deviceID
            && pin.curve25519Key == registration.servicePin.curve25519Key
    }

    public func addingSignedDevices(to existing: [CockpitDevicePin]) -> [CockpitDevicePin]? {
        guard op == .addSignedDevices, let pins, !pins.isEmpty,
              existing.contains(where: { $0.deviceID == deviceID && $0.curve25519Key == curve25519Key }) else { return nil }
        var result = existing
        for pin in pins {
            guard !pin.deviceID.isEmpty, !pin.curve25519Key.isEmpty else { return nil }
            if let prior = result.first(where: { $0.deviceID == pin.deviceID }) {
                if prior.curve25519Key != pin.curve25519Key { return nil }
            } else {
                result.append(.init(deviceID: pin.deviceID, curve25519Key: pin.curve25519Key))
            }
        }
        return result
    }
}
