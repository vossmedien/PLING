import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

@Suite("Cockpit-Vertrag und Vertrauensprüfung")
struct CockpitContractTests {
    private let now = Date(timeIntervalSince1970: 1_793_000_000)
    private let session = CockpitConversationID.session("9f2c1a44-7b3e-4f6a-9c1d-2e5b8a0c4d31")

    private func order(_ conversation: CockpitConversationID = .orchestrator, _ intent: CockpitIntent = .task,
                       _ text: String? = "Stand?", target: CockpitTarget? = nil,
                       requestID: String = UUID().uuidString.lowercased(), sentAt: Date? = nil) -> CockpitOrderEvent {
        CockpitOrderEvent(requestID: requestID, conversation: conversation, intent: intent, text: text, target: target,
                          sentAt: sentAt ?? now)
    }

    private func facts(_ body: String, type: String = CockpitEventType.order, sender: String = LabRoom.userID,
                       pin: CockpitDevicePin? = LabRoom.userPin, shield: CockpitShield = .none,
                       encrypted: Bool = true, redacted: Bool = false,
                       room: CockpitRoomFacts = LabRoom.usableRoom) -> CockpitEventFacts {
        CockpitEventFacts(eventID: "$e", eventType: type, sender: sender, room: room, encryptedOnWire: encrypted,
                          redacted: redacted, senderDeviceID: pin?.deviceID, senderCurve25519Key: pin?.curve25519Key,
                          shield: shield, body: body, originServerTS: now)
    }

    private func decide(_ facts: CockpitEventFacts) -> CockpitDecision {
        CockpitPolicy(pins: [LabRoom.userPin], now: { [now] in now }).decide(facts)
    }

    private func rejection(_ decision: CockpitDecision) -> CockpitRejection? {
        if case .reject(let reason, _, _) = decision { reason } else { nil }
    }

    // MARK: Contract

    @Test("Gültige Aufträge je Absicht")
    func validOrders() {
        #expect(order().validated(now: now) == nil)
        #expect(order(session, .note, "Hinweis").validated(now: now) == nil)
        #expect(order(session, .stop, nil).validated(now: now) == nil)
        #expect(order(session, .watch, nil).validated(now: now) == nil)
        #expect(order(session, .answer, "Ja", target: CockpitTarget(eventID: "e", eventRevision: 0)).validated(now: now) == nil)
    }

    @Test("Grenzen und falsche Gespräche werden abgelehnt")
    func invalidOrders() {
        #expect(order(.orchestrator, .task, String(repeating: "a", count: 3_001)).validated(now: now) == .tooLong)
        #expect(order(session, .note, String(repeating: "a", count: 1_001)).validated(now: now) == .tooLong)
        #expect(order(requestID: UUID().uuidString.uppercased()).validated(now: now) == .badRequestID)
        #expect(order(sentAt: now.addingTimeInterval(301)).validated(now: now) == .futureTimestamp)
        #expect(order(.orchestrator, .watch, nil).validated(now: now) == .watchNeedsSession)
        #expect(order(.orchestrator, .stop, nil).validated(now: now) == .malformed)
        #expect(order(session, .task, "x").validated(now: now) == .malformed)
        #expect(order(session, .answer, "Ja").validated(now: now) == .malformed)
        #expect(order(.orchestrator, .task, "   ").validated(now: now) == .malformed)
    }

    @Test("Gesprächskennungen: nur Orchestrator und Session mit kleingeschriebener UUID")
    func conversationIDs() {
        #expect(CockpitConversationID(validating: "orchestrator") == .orchestrator)
        #expect(CockpitConversationID(validating: "session:9f2c1a44-7b3e-4f6a-9c1d-2e5b8a0c4d31") != nil)
        #expect(CockpitConversationID(validating: "session:9F2C1A44-7B3E-4F6A-9C1D-2E5B8A0C4D31") == nil)
        #expect(CockpitConversationID(validating: "lead:3b1f0c22-5d4e-4a77-8b2c-6e9f1a3d5c70") == nil)
        let body = #"{"v":1,"request_id":"6c1d9e2a-3b4f-4a5c-8d6e-7f8091a2b3c4","conversation":"lead:x","intent":"task","text":"x","sent_at":1793000000}"#
        #expect((try? CockpitCoding.decoder().decode(CockpitOrderEvent.self, from: Data(body.utf8))) == nil)
    }

    @Test("Der Parameter-Hash hängt an Absicht, Ziel und Text")
    func hash() {
        let base = CockpitHash.params(intent: .task, conversation: .orchestrator, target: "", text: "A")
        #expect(base.count == 64)
        #expect(base == CockpitHash.params(intent: .task, conversation: .orchestrator, target: "", text: "A"))
        #expect(base != CockpitHash.params(intent: .task, conversation: .orchestrator, target: "", text: "B"))
        #expect(base != CockpitHash.params(intent: .goal, conversation: .orchestrator, target: "", text: "A"))
    }

    @Test("Bestätigung braucht UUIDs und einen 64-stelligen Hash")
    func confirmValidation() {
        let good = CockpitConfirmEvent(requestID: UUID().uuidString.lowercased(), conversation: .orchestrator,
                                       actionID: UUID().uuidString.lowercased(),
                                       paramsHash: String(repeating: "a", count: 64), sentAt: now)
        #expect(good.validated(now: now) == nil)
        var bad = good
        bad.actionID = "nicht-uuid"
        #expect(bad.validated(now: now) == .malformed)
        bad = good
        bad.paramsHash = "abc"
        #expect(bad.validated(now: now) == .malformed)
    }

    // MARK: Policy

    @Test("Vom gepinnten Gerät mit Schild none wird es ein Auftrag")
    func pinnedOrder() {
        guard case .order(let value, let relatesTo) = decide(facts(CockpitCoding.string(order()))) else {
            Issue.record("kein Auftrag"); return
        }
        #expect(value.trimmedText == "Stand?")
        #expect(relatesTo == nil)
    }

    @Test("m.room.message und Ereignisse des Dienstes sind nie Aufträge")
    func ignored() {
        #expect(decide(facts("Zitat", type: "m.room.message")) == .ignore)
        #expect(decide(facts(CockpitCoding.string(order()), sender: LabRoom.serviceUserID)) == .ignore)
        #expect(decide(facts("{}", type: CockpitEventType.stage)) == .ignore)
    }

    @Test("Jede Vertrauenslücke wird abgelehnt")
    func trustGates() {
        let body = CockpitCoding.string(order())
        var room = LabRoom.usableRoom
        room.joinedMembers = 3
        #expect(rejection(decide(facts(body, room: room))) == .wrongRoom)
        #expect(rejection(decide(facts(body, encrypted: false))) == .notEncrypted)
        #expect(rejection(decide(facts(body, redacted: true))) == .redacted)
        #expect(rejection(decide(facts(body, sender: "@fremd:labor.invalid"))) == .wrongSender)
        #expect(rejection(decide(facts(body, shield: .unverifiedIdentity))) == .untrustedShield)
        #expect(rejection(decide(facts(body, shield: .verificationViolation))) == .identityChanged)
        #expect(rejection(decide(facts(body, pin: nil))) == .unknownDevice)
        let otherKey = CockpitDevicePin(deviceID: LabRoom.userPin.deviceID, curve25519Key: "anderer-schluessel")
        #expect(rejection(decide(facts(body, pin: otherKey))) == .unknownDevice)
        #expect(rejection(decide(facts("{kaputt"))) == .malformed)
    }

    @Test("Eine Ablehnung nennt Request und Gespräch, wenn der Inhalt sie trägt")
    func rejectionCarriesRequest() {
        let value = order(session, .note, "x")
        guard case .reject(_, let request, let conversation) = decide(facts(CockpitCoding.string(value), pin: nil)) else {
            Issue.record("keine Ablehnung"); return
        }
        #expect(request == value.requestID)
        #expect(conversation == session)
    }
}
