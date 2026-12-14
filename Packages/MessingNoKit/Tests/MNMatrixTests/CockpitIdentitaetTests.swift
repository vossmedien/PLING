import Foundation
import MatrixRustSDK
import MNCockpit
import MNCockpitMatrix
import Testing

/// #39, ARCHITEKTUR §1.3 Nr. 3: after a reset of the user's identity the service relays nothing until it is coupled
/// again. The SDK keeps a room key that arrived from a verified sender "verified" for good, so the next event of
/// the pinned device still comes with the strict shield `none` (lab 09.11.); the service has to read the identity
/// itself. Invented IDs only.
@Suite("Cockpit-Chat #39: Sperre nach Identitäts-Reset")
struct CockpitIdentitaetTests {
    private let user = "@nutzer:labor.invalid"
    private let service = "@dienst:labor.invalid"
    private let pin = CockpitDevicePin(deviceID: "PLINGMAC", curve25519Key: "schluessel-mac")

    private var room: CockpitRoomFacts {
        CockpitRoomFacts(roomID: "!cockpit:labor.invalid", registered: true, encrypted: true, creatorIsService: true,
                         joinedMembers: 2, hadFormerMembers: false, tombstoned: false, userID: user,
                         serviceUserID: service)
    }

    /// An order of the pinned device as the SDK hands it over; `shield` is what its room key says.
    private func order(shield: ShieldState = .none) -> RoomMessageLikeEvent {
        let body = CockpitCoding.string(CockpitOrderEvent(conversation: .orchestrator, text: "Wie ist der Stand?"))
        return RoomMessageLikeEvent(
            eventType: .message, eventId: "$auftrag-\(UUID().uuidString)", sender: user,
            timestamp: UInt64(Date().timeIntervalSince1970 * 1_000), contentJson: body,
            encryptionInfo: EventEncryptionInfo(senderId: user, senderDeviceId: pin.deviceID,
                                                senderCurve25519Key: pin.curve25519Key, sessionId: "sitzung",
                                                shieldState: shield, shieldStateStrict: shield))
    }

    private func decide(_ event: RoomMessageLikeEvent, ownerVerified: Bool, coupled: Bool = true) -> CockpitDecision {
        let facts = CockpitMatrixFacts.userEvent(event, type: CockpitEventType.order, room: room,
                                                 ownerVerified: ownerVerified, coupled: coupled)
        return CockpitPolicy(pins: [pin]).decide(facts)
    }

    private func rejection(_ decision: CockpitDecision) -> CockpitRejection? {
        if case .reject(let reason, _, _) = decision { reason } else { nil }
    }

    @Test("Solange die Identität verifiziert ist, wird der Auftrag des gepinnten Geräts angenommen")
    func verifiedOwnerIsRelayed() {
        guard case .order = decide(order(), ownerVerified: true) else {
            Issue.record("Auftrag bei verifizierter Identität nicht angenommen")
            return
        }
    }

    @Test("Nach dem Identitäts-Reset wird der Auftrag des gepinnten Geräts abgelehnt, obwohl sein Schlüssel noch „none“ meldet")
    func resetOwnerIsNotRelayed() {
        #expect(rejection(decide(order(), ownerVerified: false)) == .identityChanged)
    }

    @Test("Auch der strikte Shield des SDK nach dem Reset (unverifiedIdentity) heißt „Identität geändert“")
    func strictShieldAfterResetAsksForRecoupling() {
        let shield = ShieldState.red(code: .unverifiedIdentity)
        #expect(rejection(decide(order(shield: shield), ownerVerified: false)) == .identityChanged)
    }

    @Test("Vor der ersten Kopplung ist eine unverifizierte Identität kein Wechsel, angenommen wird trotzdem nichts")
    func uncoupledServiceRejectsWithoutRecoupling() {
        #expect(rejection(decide(order(), ownerVerified: false, coupled: false)) == .untrustedShield)
    }

    @Test("Ein Shield des SDK bleibt bei verifizierter Identität, wie er ist")
    func otherShieldsStay() {
        let shield = ShieldState.red(code: .unknownDevice)
        #expect(rejection(decide(order(shield: shield), ownerVerified: true)) == .untrustedShield)
    }
}
