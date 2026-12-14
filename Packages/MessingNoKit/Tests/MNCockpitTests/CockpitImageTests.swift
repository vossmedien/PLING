import CryptoKit
import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

@Suite("Cockpit-Bilddaten")
struct CockpitImageTests {
    private let now = Date(timeIntervalSince1970: 1_793_000_000)
    private let requestID = "9f2c1a44-7b3e-4f6a-9c1d-2e5b8a0c4d31"

    @Test("Nur eine gültige Note mit Binding darf einen Bilddigest tragen")
    func imageOrderContract() {
        let digest = hash(Data("bild".utf8))
        let target = CockpitTarget(binding: "lauf", imageSHA256: digest)
        let valid = CockpitOrderEvent(v: 2, requestID: requestID, conversation: .session(requestID), intent: .note,
                                      text: "Bild", target: target, sentAt: now)
        #expect(valid.validated(now: now) == nil)
        var oldVersion = valid
        oldVersion.v = 1
        #expect(oldVersion.validated(now: now) == .malformed)
        var invalid = valid
        invalid.intent = .answer
        #expect(invalid.validated(now: now) == .malformed)
        invalid = valid
        invalid.target?.imageSHA256 = digest.uppercased()
        #expect(invalid.validated(now: now) == .malformed)
    }

    @Test("Bildteile durchlaufen die vorhandenen Vertrauensgates")
    func policyTrustsPinnedImagePart() {
        let part = CockpitImagePart(requestID: requestID, index: 0, count: 1, bytes: Data("bild".utf8), sentAt: now)
        let facts = CockpitEventFacts(eventID: "$image", eventType: CockpitEventType.imagePart, sender: LabRoom.userID,
                                      room: LabRoom.usableRoom, encryptedOnWire: true, senderDeviceID: LabRoom.userPin.deviceID,
                                      senderCurve25519Key: LabRoom.userPin.curve25519Key, body: CockpitCoding.string(part),
                                      originServerTS: now)
        let policy = CockpitPolicy(pins: [LabRoom.userPin], now: { [now] in now })
        guard case .imagePart(let decoded, let deviceID) = policy.decide(facts) else {
            Issue.record("Teil nicht angenommen"); return
        }
        #expect(decoded == part)
        #expect(deviceID == LabRoom.userPin.deviceID)
    }

    @Test("Reassembly bindet Gerät, Reihenfolge, Zeit und Digest")
    func bufferReassemblesOnlyVerifiedParts() {
        let bytes = Data([0xFF, 0xD8, 0x01, 0x02, 0x03, 0xFF, 0xD9])
        let first = CockpitImagePart(requestID: requestID, index: 0, count: 2, bytes: bytes.prefix(5), sentAt: now)
        let second = CockpitImagePart(requestID: requestID, index: 1, count: 2, bytes: bytes.dropFirst(5), sentAt: now)
        var buffer = CockpitImageBuffer()
        let digest = hash(bytes)
        #expect(buffer.append(second, from: "device", expectedSHA256: digest, now: now) == .pending)
        #expect(buffer.append(first, from: "device", expectedSHA256: digest, now: now) == .complete(bytes))

        let stale = CockpitImagePart(requestID: requestID, index: 0, count: 1, bytes: bytes,
                                     sentAt: now.addingTimeInterval(-301))
        #expect(buffer.append(stale, from: "device", expectedSHA256: digest, now: now) == .rejected)
        let wrongDigest = String(repeating: "0", count: 64)
        let one = CockpitImagePart(requestID: requestID, index: 0, count: 1, bytes: bytes, sentAt: now)
        #expect(buffer.append(one, from: "other-device", expectedSHA256: wrongDigest, now: now) == .rejected)
    }

    private func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
