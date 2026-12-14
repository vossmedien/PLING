import Foundation
import MNCockpit

/// An in-process stand-in for the encrypted room, with invented accounts and devices. The model's events go
/// to the service as trusted user events; the service's events come back to the app's mirror as trusted
/// service events. It proves the loop model → engine → Cockpit port → mirror without Matrix; the real
/// cryptography is the SDK's and is not pretended here.
public actor LabRoom: CockpitTransport {
    public static let userID = "@nutzer:labor.invalid"
    public static let serviceUserID = "@dienst:labor.invalid"
    public static let roomID = "!cockpit:labor.invalid"
    public static let userPin = CockpitDevicePin(deviceID: "LABORNUTZER", curve25519Key: "labor-nutzer-schluessel",
                                                 confirmedAt: Date(timeIntervalSince1970: 1_790_000_000))
    public static let servicePin = CockpitDevicePin(deviceID: "LABORDIENST", curve25519Key: "labor-dienst-schluessel",
                                                    confirmedAt: Date(timeIntervalSince1970: 1_790_000_000))

    public static var usableRoom: CockpitRoomFacts {
        CockpitRoomFacts(roomID: roomID, registered: true, encrypted: true, creatorIsService: true, joinedMembers: 2,
                         hadFormerMembers: false, tombstoned: false, userID: userID, serviceUserID: serviceUserID)
    }

    private var room: CockpitRoomFacts
    private var counter = 0
    private var continuation: AsyncStream<CockpitEventFacts>.Continuation?
    private var mirror: CockpitMirror?
    private var onChange: (@Sendable () async -> Void)?
    private let now: @Sendable () -> Date
    public private(set) var timeline: [(type: String, sender: String, body: String, relatesTo: String?)] = []

    public init(room: CockpitRoomFacts = LabRoom.usableRoom, now: @escaping @Sendable () -> Date = Date.init) {
        self.room = room
        self.now = now
    }

    public func connect(mirror: CockpitMirror, onChange: (@Sendable () async -> Void)? = nil) {
        self.mirror = mirror
        self.onChange = onChange
    }

    public func setRoom(_ value: CockpitRoomFacts) { room = value }

    public nonisolated func events() -> AsyncStream<CockpitEventFacts> {
        AsyncStream { continuation in Task { await self.attach(continuation) } }
    }

    private func attach(_ continuation: AsyncStream<CockpitEventFacts>.Continuation) {
        self.continuation = continuation
    }

    private func nextID() -> String {
        counter += 1
        return "$labor-\(counter)"
    }

    private func facts(_ type: String, sender: String, pin: CockpitDevicePin, body: String,
                       relatesTo: String?) -> CockpitEventFacts {
        CockpitEventFacts(eventID: nextID(), eventType: type, sender: sender, room: room, encryptedOnWire: true,
                          senderDeviceID: pin.deviceID, senderCurve25519Key: pin.curve25519Key, shield: .none,
                          relatesTo: relatesTo, body: body, originServerTS: now())
    }

    /// The user's event, as the app's Matrix client would send it. Returns the facts the service sees.
    @discardableResult
    public func post(type: String, body: String, relatesTo: String?) async -> CockpitEventFacts {
        let event = facts(type, sender: Self.userID, pin: Self.userPin, body: body, relatesTo: relatesTo)
        timeline.append((type, Self.userID, body, relatesTo))
        await mirror?.ingest(event)
        continuation?.yield(event)
        return event
    }

    public func publish(_ outbound: CockpitOutbound) async throws -> String? {
        let event = facts(outbound.eventType, sender: Self.serviceUserID, pin: Self.servicePin, body: outbound.body,
                          relatesTo: nil)
        timeline.append((outbound.eventType, Self.serviceUserID, outbound.body, nil))
        await mirror?.ingest(event)
        await onChange?()
        return event.eventID
    }

    public func roomFacts() async -> CockpitRoomFacts? { room }

    public func stop() async {
        continuation?.finish()
        continuation = nil
    }
}

/// Sends the model's events into a `LabRoom`.
@MainActor
public final class LabRoomSender: CockpitSender {
    private let room: LabRoom

    public init(room: LabRoom) { self.room = room }

    public func send(eventType: String, body: String, relatesTo: String?) async throws {
        await room.post(type: eventType, body: body, relatesTo: relatesTo)
    }
}
