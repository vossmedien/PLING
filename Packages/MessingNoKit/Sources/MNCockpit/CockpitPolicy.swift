import Foundation

/// A device the user confirmed for the cockpit chat. These are the fields the MatrixRustSDK delivers for
/// an encrypted event (`EventEncryptionInfo`): the sending device "as claimed" and its curve25519 key.
public struct CockpitDevicePin: Codable, Hashable, Sendable {
    public var deviceID: String
    public var curve25519Key: String
    public var confirmedAt: Date

    public init(deviceID: String, curve25519Key: String, confirmedAt: Date = Date()) {
        self.deviceID = deviceID
        self.curve25519Key = curve25519Key
        self.confirmedAt = confirmedAt
    }
}

/// `TimelineEventShieldStateCode` of MatrixRustSDK 26.10.27 (`shieldStateStrict`); `none` is no shield.
public enum CockpitShield: String, Codable, Sendable {
    case none
    case authenticityNotGuaranteed
    case unknownDevice
    case unsignedDevice
    case unverifiedIdentity
    case verificationViolation
    case mismatchedSender
    case sentInClear
}

/// What the transport knows about the room an event arrived in (§1.4).
public struct CockpitRoomFacts: Equatable, Sendable {
    public var roomID: String
    public var registered: Bool
    public var encrypted: Bool
    public var creatorIsService: Bool
    public var joinedMembers: Int
    public var hadFormerMembers: Bool
    public var tombstoned: Bool
    public var userID: String
    public var serviceUserID: String
    /// Anyone but the user and the service holds or held a membership (invited, knocking, joined, left).
    public var foreignMembers: Bool

    public init(roomID: String, registered: Bool, encrypted: Bool, creatorIsService: Bool,
                joinedMembers: Int, hadFormerMembers: Bool, tombstoned: Bool, userID: String,
                serviceUserID: String, foreignMembers: Bool = false) {
        self.roomID = roomID
        self.registered = registered
        self.encrypted = encrypted
        self.creatorIsService = creatorIsService
        self.joinedMembers = joinedMembers
        self.hadFormerMembers = hadFormerMembers
        self.tombstoned = tombstoned
        self.userID = userID
        self.serviceUserID = serviceUserID
        self.foreignMembers = foreignMembers
    }

    /// Exactly the user and the service, encrypted from the start, created by the service, never tombstoned.
    public var isUsable: Bool {
        registered && encrypted && creatorIsService && joinedMembers == 2 && !hadFormerMembers && !tombstoned
            && !foreignMembers
    }
}

/// What Pling checks before a registered room may carry its orders (§1.4, review 2b B1). The registration in the
/// account data can be written by any device of the account and by the server; it only names a room. The room
/// itself must be the hardened one (exactly the user and the registered service, created by it, encrypted), and
/// the user must have verified the service's identity. That the pinned device speaks for that identity shows the
/// first trusted service event (strict shield `none` from exactly the pinned device, `CockpitMirror.trusted`).
public enum CockpitTransportCheck {
    public static let notReady = "Der Cockpit-Raum ist auf diesem Gerät noch nicht bereit."
    public static let roomRefused =
        "Der Cockpit-Raum erfüllt die Bedingungen nicht (Mitglieder, Ersteller oder Verschlüsselung). Es wird nichts gesendet."
    public static let serviceUnverified = "Der Cockpit-Dienst ist nicht verifiziert. Es wird nichts gesendet."
    public static let changed =
        "Die Cockpit-Kopplung zeigt auf einen anderen Raum oder Dienst. Bitte am Mac neu koppeln oder die Änderung bestätigen."

    /// nil: the registration may carry orders; otherwise the reason it may not.
    public static func refusal(room: CockpitRoomFacts?, serviceVerified: Bool,
                               registration: CockpitRegistration) -> String? {
        guard let room, room.roomID == registration.roomID, room.serviceUserID == registration.serviceUserID else {
            return notReady
        }
        guard room.isUsable else { return roomRefused }
        guard serviceVerified else { return serviceUnverified }
        return nil
    }
}

/// One decrypted timeline event as the transport hands it over.
public struct CockpitEventFacts: Sendable {
    public var eventID: String
    public var eventType: String
    public var sender: String
    public var room: CockpitRoomFacts
    public var encryptedOnWire: Bool
    public var redacted: Bool
    public var senderDeviceID: String?
    public var senderCurve25519Key: String?
    public var shield: CockpitShield
    /// The event this one replies to (`m.relates_to`). It sits in clear text next to the ciphertext, so
    /// it only has to agree with the encrypted `target`; it never decides alone (§1.6, N12).
    public var relatesTo: String?
    public var body: String
    public var originServerTS: Date

    public init(eventID: String, eventType: String, sender: String, room: CockpitRoomFacts,
                encryptedOnWire: Bool, redacted: Bool = false, senderDeviceID: String? = nil,
                senderCurve25519Key: String? = nil, shield: CockpitShield = .none, relatesTo: String? = nil,
                body: String, originServerTS: Date) {
        self.eventID = eventID
        self.eventType = eventType
        self.sender = sender
        self.room = room
        self.encryptedOnWire = encryptedOnWire
        self.redacted = redacted
        self.senderDeviceID = senderDeviceID
        self.senderCurve25519Key = senderCurve25519Key
        self.shield = shield
        self.relatesTo = relatesTo
        self.body = body
        self.originServerTS = originServerTS
    }
}

public enum CockpitDecision: Equatable, Sendable {
    case order(CockpitOrderEvent, relatesTo: String?)
    case confirm(CockpitConfirmEvent)
    /// Image data is exposed only after the same room, encryption, sender, shield and pinned-device checks as orders.
    case imagePart(CockpitImagePart, senderDeviceID: String)
    case refresh
    case reject(CockpitRejection, requestID: String?, conversation: CockpitConversationID?)
    /// Not an order: other event types, the service's own events, text from anywhere. Never executed.
    case ignore
}

/// The trust gate of §1.3/§1.6. Only the own event type, in the registered room, from the user's
/// account, from a pinned device and key, with `shieldStateStrict == .none`, becomes an order.
public struct CockpitPolicy: Sendable {
    public var pins: [CockpitDevicePin]
    public var now: @Sendable () -> Date

    public init(pins: [CockpitDevicePin], now: @escaping @Sendable () -> Date = Date.init) {
        self.pins = pins
        self.now = now
    }

    public func decide(_ facts: CockpitEventFacts) -> CockpitDecision {
        guard CockpitEventType.fromUser.contains(facts.eventType) else { return .ignore }
        guard facts.sender != facts.room.serviceUserID else { return .ignore }
        let probe = Self.probe(facts.body)
        func reject(_ reason: CockpitRejection) -> CockpitDecision {
            .reject(reason, requestID: probe.requestID, conversation: probe.conversation)
        }

        guard facts.room.isUsable else { return reject(.wrongRoom) }
        guard facts.encryptedOnWire else { return reject(.notEncrypted) }
        guard !facts.redacted else { return reject(.redacted) }
        guard facts.sender == facts.room.userID else { return reject(.wrongSender) }
        switch facts.shield {
        case .none: break
        case .verificationViolation: return reject(.identityChanged)
        default: return reject(.untrustedShield)
        }
        guard let deviceID = facts.senderDeviceID, let key = facts.senderCurve25519Key,
              pins.contains(where: { $0.deviceID == deviceID && $0.curve25519Key == key }) else {
            return reject(.unknownDevice)
        }

        let decoder = CockpitCoding.decoder()
        let data = Data(facts.body.utf8)
        switch facts.eventType {
        case CockpitEventType.refresh:
            guard let request = try? decoder.decode(CockpitRefresh.self, from: data),
                  abs(now().timeIntervalSince(request.at)) <= 60 else { return .ignore }
            return .refresh
        case CockpitEventType.order:
            guard let order = try? decoder.decode(CockpitOrderEvent.self, from: data) else { return reject(.malformed) }
            if let rejection = order.validated(now: now()) { return reject(rejection) }
            return .order(order, relatesTo: facts.relatesTo)
        case CockpitEventType.imagePart:
            guard let part = try? decoder.decode(CockpitImagePart.self, from: data), part.isValid(now: now()),
                  let deviceID = facts.senderDeviceID else { return reject(.malformed) }
            return .imagePart(part, senderDeviceID: deviceID)
        default:
            guard let confirm = try? decoder.decode(CockpitConfirmEvent.self, from: data) else { return reject(.malformed) }
            if let rejection = confirm.validated(now: now()) { return reject(rejection) }
            return .confirm(confirm)
        }
    }

    /// A rejection is shown in the right conversation when the body names one; nothing else is read.
    private static func probe(_ body: String) -> (requestID: String?, conversation: CockpitConversationID?) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else {
            return (nil, nil)
        }
        let requestID = (object["request_id"] as? String).flatMap { UUID(uuidString: $0) != nil ? $0.lowercased() : nil }
        let conversation = (object["conversation"] as? String).flatMap(CockpitConversationID.init(validating:))
        return (requestID, conversation)
    }
}
