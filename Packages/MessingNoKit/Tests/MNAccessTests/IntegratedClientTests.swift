import XCTest
import MNAccess

final class IntegratedClientTests: XCTestCase {
    private func document() -> GrantDocument {
        let grant = Grant(name: "Assistent", clientClass: .integrated, capabilities: [.contentRead],
                          roomIDs: ["!privat"], maxAgeDays: nil, tokenHash: Data())
        return GrantDocument(enabled: false, grants: [grant], roomCategories: ["!privat": .private])
    }

    func testIntegratedClientIsUsableButExternalIsNot() {
        XCTAssertTrue(ClientClass.integrated.isAllowedInStage1)
        XCTAssertTrue(ClientClass.local.isAllowedInStage1)
        XCTAssertFalse(ClientClass.external.isAllowedInStage1)
    }

    func testAssistantIgnoresTheMCPSwitchButKeepsTheRoomRules() {
        let document = document()
        let grant = document.grants[0]
        let policy = Policy(document: document)
        // The MCP master switch is off; the assistant has its own switch.
        XCTAssertEqual(policy.authorize(grantID: grant.id, capability: .contentRead, roomID: "!privat"),
                       .deny(.serverOff))
        XCTAssertEqual(policy.authorize(grantID: grant.id, capability: .contentRead, roomID: "!privat",
                                        masterSwitchRequired: false), .allow)
    }

    func testBusinessAndNeverRoomsStayLockedForTheAssistant() {
        var document = document()
        document.roomCategories["!buero"] = .business
        let grant = document.grants[0]
        var widened = grant
        widened.roomIDs.insert("!buero")
        document.grants = [widened]
        let policy = Policy(document: document)
        XCTAssertEqual(policy.authorize(grantID: grant.id, capability: .contentRead, roomID: "!buero",
                                        masterSwitchRequired: false), .deny(.roomNotGranted))

        document.neverRoomIDs.insert("!privat")
        let blocked = Policy(document: document)
        XCTAssertEqual(blocked.authorize(grantID: grant.id, capability: .contentRead, roomID: "!privat",
                                         masterSwitchRequired: false), .deny(.roomNotGranted))
    }

    func testCategoryChangeStampsTheSyncTime() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("messingno-grants-\(UUID().uuidString)", isDirectory: true)
        let store = GrantStore(directory: directory, secrets: MemorySecretStorage())
        try await store.setCategory(.private, for: "!a")
        let document = try await store.document()
        XCTAssertNotNil(document.roomSettingsUpdatedAt)
    }

    func testIntegratedClientHasNoWriteCapability() {
        XCTAssertTrue(Capability.writeCapabilities.isEmpty)
        for capability in Capability.allCases {
            XCTAssertFalse(["send", "receipt", "join", "typing"].contains(capability.rawValue))
        }
    }
}
