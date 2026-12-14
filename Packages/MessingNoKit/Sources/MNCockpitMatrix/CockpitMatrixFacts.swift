import Foundation
import MatrixRustSDK
import MNCockpit

/// Reads what the trust rules need from the SDK (ARCHITEKTUR §1.3 Nr. 3 and 5, §1.4). The service and the
/// app's mirror use the same mapping, so both sides judge an event by the same facts.
public enum CockpitMatrixFacts {
    /// Every event type of the cockpit chat. The service listens to the user's, the app to the service's.
    public static let userEventTypes = Array(CockpitEventType.fromUser).sorted()
    public static let serviceEventTypes = [CockpitEventType.stage, CockpitEventType.reply, CockpitEventType.meta,
                                           CockpitEventType.status, CockpitEventType.confirmRequest]

    public static func shield(_ state: ShieldState) -> CockpitShield {
        switch state {
        case .none: .none
        case .red(let code), .grey(let code): shield(code)
        }
    }

    static func shield(_ code: TimelineEventShieldStateCode) -> CockpitShield {
        switch code {
        case .authenticityNotGuaranteed: .authenticityNotGuaranteed
        case .unknownDevice: .unknownDevice
        case .unsignedDevice: .unsignedDevice
        case .unverifiedIdentity: .unverifiedIdentity
        case .verificationViolation: .verificationViolation
        case .mismatchedSender: .mismatchedSender
        case .sentInClear: .sentInClear
        }
    }

    /// The facts of one event. Without `encryptionInfo` the event came in clear and is rejected by the policy;
    /// the strict shield decides, never the lenient one.
    public static func event(_ event: RoomMessageLikeEvent, type: String, room: CockpitRoomFacts) -> CockpitEventFacts {
        let info = event.encryptionInfo
        return CockpitEventFacts(
            eventID: event.eventId, eventType: type, sender: event.sender, room: room,
            encryptedOnWire: info != nil, redacted: event.contentJson.isEmpty || event.contentJson == "{}",
            senderDeviceID: info?.senderDeviceId, senderCurve25519Key: info?.senderCurve25519Key,
            shield: info.map { shield($0.shieldStateStrict) } ?? .sentInClear,
            relatesTo: replyTarget(event.contentJson), body: event.contentJson,
            originServerTS: Date(timeIntervalSince1970: TimeInterval(event.timestamp) / 1000))
    }

    /// The facts of one event of the user as the service judges it (§1.3 Nr. 3, #39). The event's own shield is
    /// not enough after a reset of the user's identity: the SDK decides a room key's sender once, when the key
    /// arrives, and never recalculates a verified one (`SenderData::should_recalculate`), so the pinned device's
    /// next event still comes with the strict shield `none`; and where the SDK does see the change, its strict
    /// shield reports it as `unverifiedIdentity`, never as a violation. The service therefore reads the owner's
    /// identity itself with every event. A coupled service verified its owner once, so an owner it no longer holds
    /// as verified means the identity changed: every event is a violation until a new coupling. Before the first
    /// coupling the same state is only an unverified identity; nothing is accepted either way.
    public static func userEvent(_ event: RoomMessageLikeEvent, type: String, room: CockpitRoomFacts,
                                 ownerVerified: Bool, coupled: Bool) -> CockpitEventFacts {
        var facts = Self.event(event, type: type, room: room)
        if !ownerVerified, facts.encryptedOnWire {
            facts.shield = coupled ? .verificationViolation : .unverifiedIdentity
        }
        return facts
    }

    /// `m.relates_to.m.in_reply_to.event_id`, in clear next to the ciphertext. It only has to agree with the
    /// encrypted target (N12).
    static func replyTarget(_ content: String) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(content.utf8))) as? [String: Any],
              let relates = object["m.relates_to"] as? [String: Any],
              let reply = relates["m.in_reply_to"] as? [String: Any] else { return nil }
        return reply["event_id"] as? String
    }

    /// The room facts of §1.4. Any member besides the user and the service, in any membership, locks the room;
    /// so does a leave or ban, a tombstone, a missing encryption or another creator.
    /// `server` is the server's own member list where the caller has read it (`CockpitRaumMitglieder`); the SDK's
    /// store alone holds only what the sync delivered.
    public static func room(_ room: Room, registered: Bool, userID: String, serviceUserID: String,
                            server: [String: CockpitMitgliedschaft]? = nil) async -> CockpitRoomFacts? {
        guard let info = try? await room.roomInfo() else { return nil }
        var lokal: [String: CockpitMitgliedschaft] = [:]
        let members = try? await room.membersNoSync()
        if let members {
            while let chunk = members.nextChunk(chunkSize: 50) {
                for member in chunk {
                    switch member.membership {
                    case .join: lokal[member.userId] = .join
                    case .invite: lokal[member.userId] = .invite
                    case .leave: lokal[member.userId] = .leave
                    case .ban: lokal[member.userId] = .ban
                    case .knock: lokal[member.userId] = .knock
                    case .custom: lokal[member.userId] = .sonst
                    }
                }
            }
        }
        // A store that could not be read has no veto to add; the server's list alone opens nothing (review 21.11.).
        let mitglieder = CockpitRaumMitglieder.zaehle(lokal: lokal, server: members == nil ? nil : server,
                                                     userID: userID, serviceUserID: serviceUserID)
        let creators = info.creators ?? []
        return CockpitRoomFacts(
            roomID: room.id(), registered: registered, encrypted: await room.isEncrypted(),
            creatorIsService: creators == [serviceUserID], joinedMembers: mitglieder.beigetreten,
            hadFormerMembers: mitglieder.ehemalige, tombstoned: info.successorRoom != nil, userID: userID,
            serviceUserID: serviceUserID, foreignMembers: mitglieder.fremde)
    }
}

/// Forwards SDK callbacks into a closure; the handle must be kept alive as long as the subscription runs.
final class CockpitEventListener: RoomMessageLikeEventsListener, @unchecked Sendable {
    private let handler: @Sendable (RoomMessageLikeEvent) -> Void
    init(_ handler: @escaping @Sendable (RoomMessageLikeEvent) -> Void) { self.handler = handler }
    func onEvent(event: RoomMessageLikeEvent) { handler(event) }
}

/// Subscribes to the given cockpit event types of one room. Only events from the sync arrive, never from
/// pagination (§1.3 Nr. 6); the sender keeps the request ID for a resend.
public final class CockpitRoomSubscription: @unchecked Sendable {
    private var handles: [TaskHandle] = []

    public init(room: Room, types: [String], onEvent: @escaping @Sendable (RoomMessageLikeEvent, String) -> Void) {
        handles = types.map { type in
            room.subscribeToMessageLikeEvents(eventType: messageLikeEventTypeFromString(s: type),
                                              listener: CockpitEventListener { onEvent($0, type) })
        }
    }

    public func cancel() {
        handles.forEach { $0.cancel() }
        handles.removeAll()
    }

    deinit { cancel() }
}

/// The app's mirror feed (ARCHITEKTUR §1.3 Nr. 5, F6): the service's events and the user's own orders of the
/// registered room, in arrival order, each judged with the room facts of that moment. What counts is decided by
/// `CockpitMirror`, never here. Keep the feed alive as long as the mirror should follow the room.
public final class CockpitMirrorFeed: @unchecked Sendable {
    public static let types = CockpitMatrixFacts.serviceEventTypes + [CockpitEventType.order]

    private let subscription: CockpitRoomSubscription
    private let consumer: Task<Void, Never>

    public init(room: Room, userID: String, serviceUserID: String,
                onFacts: @escaping @Sendable (CockpitEventFacts) async -> Void) {
        let (raw, feed) = AsyncStream.makeStream(of: (RoomMessageLikeEvent, String).self)
        subscription = CockpitRoomSubscription(room: room, types: Self.types) { event, type in feed.yield((event, type)) }
        consumer = Task {
            for await (event, type) in raw {
                guard let facts = await CockpitMatrixFacts.room(room, registered: true, userID: userID,
                                                                serviceUserID: serviceUserID) else { continue }
                await onFacts(CockpitMatrixFacts.event(event, type: type, room: facts))
            }
        }
    }

    public func cancel() {
        subscription.cancel()
        consumer.cancel()
    }

    deinit { cancel() }
}
