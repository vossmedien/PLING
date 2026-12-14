import CryptoKit
import Foundation
import Testing
@testable import MNAccess
@testable import MNAsk

/// The assistant's three switches live in the signed document. A file from an older build must keep loading, and a
/// switch must then be writable — otherwise the setup shows three switches that jump back without a reason
/// (build 427: none of the three could be turned on, and the chat could not read).
struct AssistentSchalterTests {
    /// The payload as builds up to 254 wrote it: no `assistantSwitches`, a grant without the two later fields.
    private struct LegacyDocument: Codable {
        var enabled: Bool
        var grants: [LegacyGrant]
        var neverRoomIDs: Set<String>
        var roomCategories: [String: RoomCategory]
        var roomSettingsUpdatedAt: Date?
    }

    private struct LegacyGrant: Codable {
        var id: UUID
        var name: String
        var clientClass: ClientClass
        var capabilities: Set<Capability>
        var roomIDs: Set<String>
        var maxAgeDays: Int?
        var createdAt: Date
        var expiresAt: Date?
        var readWhileLocked: Bool
        var confirmedAt: Date?
        var handleKey: Data
        var tokenHash: Data
    }

    static func legacyPayload(switches: Bool, newGrantFields: Bool) throws -> Data {
        let grant = LegacyGrant(id: UUID(), name: "Assistent", clientClass: .integrated,
                                capabilities: [.contentRead], roomIDs: ["!p:hs"], maxAgeDays: nil,
                                createdAt: Date(timeIntervalSince1970: 1_760_000_000), expiresAt: nil,
                                readWhileLocked: false, confirmedAt: nil,
                                handleKey: Data(repeating: 1, count: 32), tokenHash: Data(repeating: 2, count: 32))
        let document = LegacyDocument(enabled: true, grants: [grant], neverRoomIDs: [],
                                      roomCategories: ["!p:hs": .private, "!b:hs": .business],
                                      roomSettingsUpdatedAt: nil)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        var payload = try encoder.encode(document)
        var object = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        if switches {
            object["assistantSwitches"] = ["enabled": true, "cloudEnabled": true, "voiceInAnswers": false]
        }
        if newGrantFields {
            var grants = try #require(object["grants"] as? [[String: Any]])
            grants[0]["noOtherToolsConfirmed"] = true
            object["grants"] = grants
        }
        payload = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return payload
    }

    static func decode(_ payload: Data) throws -> GrantDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(GrantDocument.self, from: payload)
    }

    // MARK: The migration

    @Test func fileWithoutTheAssistantSwitchesStillLoadsAndKeepsThemOff() throws {
        let document = try Self.decode(try Self.legacyPayload(switches: false, newGrantFields: false))
        #expect(document.grants.count == 1)
        #expect(document.grants[0].roomIDs == ["!p:hs"])
        #expect(!document.assistantSwitches.enabled)
        #expect(!document.assistantSwitches.cloudEnabled)
        #expect(!document.assistantSwitches.voiceInAnswers)
    }

    @Test func grantWithoutTheLaterFieldsStillLoadsUnconfirmed() throws {
        let document = try Self.decode(try Self.legacyPayload(switches: true, newGrantFields: false))
        #expect(!document.grants[0].noOtherToolsConfirmed)
        #expect(document.grants[0].confirmedParentPath == nil)
        #expect(document.assistantSwitches.cloudEnabled)
    }

    /// The room rules are unchanged by the migration: a private room stays grantable, a business room does not.
    @Test func theMigratedDocumentStillKnowsItsRooms() throws {
        let document = try Self.decode(try Self.legacyPayload(switches: false, newGrantFields: false))
        #expect(document.category(of: "!p:hs") == .private)
        #expect(!document.category(of: "!b:hs").isGrantable)
        #expect(!document.category(of: "!unknown:hs").isGrantable)
    }

    @Test func anOldSignedFileCanBeLoadedAndTheSwitchWritten() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("messingno-migration-\(UUID().uuidString)", isDirectory: true)
        let secrets = MemorySecretStorage()
        let store = GrantStore(directory: directory, secrets: secrets)
        // The signed file of an older build: same envelope, payload without the later keys.
        let key = Grant.randomKey()
        try secrets.write(key, account: "grants.hmac")
        try secrets.write(Data("1".utf8), account: "grants.counter")
        let payload = try Self.legacyPayload(switches: false, newGrantFields: false)
        var macData = Data("1:1:".utf8)
        macData.append(payload)
        let mac = HMAC<SHA256>.authenticationCode(for: macData, using: SymmetricKey(data: key))
        let envelope: [String: Any] = ["schema": 1, "counter": 1,
                                       "payload": payload.base64EncodedString(),
                                       "hmac": Data(mac).base64EncodedString()]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: envelope).write(to: store.fileURL)

        let paths = AssistantPaths(directory: directory)
        let access = AssistantAccess(port: EmptyAssistantPort(), grants: store,
                                     limits: LimitLedger(configuration: .assistant),
                                     audit: AuditLog(directory: paths.directory, secrets: MemorySecretStorage()))
        #expect(!(try await access.switches()).enabled)
        try await access.setEnabled(true)
        try await access.setCloud(true)
        try await access.setVoiceInAnswers(true)
        // A second store on the same file, as the next start does it: all three are still on.
        let reopened = GrantStore(directory: directory, secrets: secrets)
        let switches = try await reopened.document().assistantSwitches
        #expect(switches.enabled)
        #expect(switches.cloudEnabled)
        #expect(switches.voiceInAnswers)
    }

    // MARK: N16: prepare and the exclusions across two devices

    private func makeAccess(_ store: GrantStore, now: Date = Date()) -> AssistantAccess {
        AssistantAccess(port: EmptyAssistantPort(), grants: store, limits: LimitLedger(configuration: .assistant),
                        audit: AuditLog(directory: FileManager.default.temporaryDirectory
                            .appendingPathComponent("messingno-audit-\(UUID().uuidString)", isDirectory: true),
                                        secrets: MemorySecretStorage()),
                        now: { now })
    }

    @Test func prepareTurnsBothSwitchesOnAndPCCKeepsOff() async throws {
        let store = GrantStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("messingno-prepare-\(UUID().uuidString)", isDirectory: true),
                               secrets: MemorySecretStorage())
        var old = GrantDocument()
        // An older installation had PCC on and the assistant switches off.
        old.assistantSwitches = AssistantSwitches(enabled: false, cloudEnabled: true, voiceInAnswers: false)
        try await store.save(old)

        let access = makeAccess(store)
        try await access.prepare()
        let switches = try await store.document().assistantSwitches
        #expect(switches.enabled)
        #expect(switches.voiceInAnswers)
        #expect(!switches.cloudEnabled, "Private Cloud Compute stays off after the migration")
        let nachher = try await store.document()
        #expect(nachher.assistantDefaults == AssistantAccess.assistantDefaultsVersion)

        // A later deliberate switch-off survives every further start.
        try await access.setEnabled(false)
        try await access.prepare()
        let spaeter = try await store.document()
        #expect(!spaeter.assistantSwitches.enabled)
    }

    @Test func prepareCarriesTheNeverListIntoTheExclusions() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("messingno-never-\(UUID().uuidString)", isDirectory: true)
        let store = GrantStore(directory: directory, secrets: MemorySecretStorage())
        var old = GrantDocument(neverRoomIDs: ["!x", "!y"])
        old.assistantDefaults = 0
        try await store.save(old)

        try await makeAccess(store).prepare()
        let document = try await store.document()
        #expect(document.assistantExcludedRoomIDs == ["!x", "!y"])
        #expect(document.assistantExclusionsUpdatedAt != nil, "a real carry-over may travel")
    }

    /// The switches are not part of the account data, so they must not move the shared stamp.
    @Test func theSwitchSettersLeaveTheSharedStampAlone() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("messingno-stamp-\(UUID().uuidString)", isDirectory: true)
        let store = GrantStore(directory: directory, secrets: MemorySecretStorage())
        let alt = Date(timeIntervalSince1970: 1_760_000_000)
        var document = GrantDocument()
        document.roomSettingsUpdatedAt = alt
        try await store.save(document)

        let access = makeAccess(store, now: alt.addingTimeInterval(600))
        try await access.setEnabled(false)
        try await access.setCloud(true)
        try await access.setVoiceInAnswers(false)
        let danach = try await store.document()
        #expect(danach.roomSettingsUpdatedAt == alt)
    }

    /// A file that is really broken still locks the store; the tolerant decoding must not turn an alarm into "off".
    @Test func aBrokenSignatureStillLocksTheStore() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("messingno-broken-\(UUID().uuidString)", isDirectory: true)
        let secrets = MemorySecretStorage()
        try secrets.write(Grant.randomKey(), account: "grants.hmac")
        try secrets.write(Data("1".utf8), account: "grants.counter")
        let payload = try Self.legacyPayload(switches: false, newGrantFields: false)
        let envelope: [String: Any] = ["schema": 1, "counter": 1,
                                       "payload": payload.base64EncodedString(),
                                       "hmac": Data(repeating: 9, count: 32).base64EncodedString()]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: envelope).write(to: GrantStore(directory: directory,
                                                                                  secrets: secrets).fileURL)
        let store = GrantStore(directory: directory, secrets: secrets)
        await #expect(throws: GrantStoreError.self) { _ = try await store.document() }
    }
}

private struct EmptyAssistantPort: MessageReadPort {
    func status() async throws -> PortStatus {
        PortStatus(appVersion: "test", startedAt: Date(), stores: [:], roomsByNetwork: [:],
                   roomsTotal: 0, unreadableRooms: 0)
    }
    func rooms() async throws -> [ReadRoom] { [] }
    func messages(roomID: String, limit: Int, before: String?) async throws -> PortPage { PortPage(messages: []) }
    func event(roomID: String, eventID: String) async throws -> ReadMessage? { nil }
    func search(term: String, limit: Int, allowedRoomIDs: Set<String>) async throws -> PortPage { PortPage(messages: []) }
}
