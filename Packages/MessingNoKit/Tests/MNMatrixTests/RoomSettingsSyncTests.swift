import XCTest
import MNAccess
@testable import MNMatrix

final class LastMessageRedactionTests: XCTestCase {
    func testDeletedEventIsNamedAndNotAsked() throws {
        let json = """
        {"chunk":[
          {"event_id":"$a","content":{"msgtype":"m.text","body":"weg"},"unsigned":{"redacted_because":{}}},
          {"event_id":"$b","content":{"msgtype":"m.text","body":"da"}}
        ],"end":"next"}
        """
        let page = try LastMessageEvents.decode(Data(json.utf8))
        XCTAssertEqual(page.eventIDs, ["$b"])
        XCTAssertEqual(page.redactedEventIDs, ["$a"])
        XCTAssertEqual(page.end, "next")
    }
}

final class RoomOpenPlanTests: XCTestCase {
    func testSilentJumpSendsNoReceiptAndMarksNothing() {
        let silent = RoomOpenPlan(focusEventID: "e", silentOpen: true)
        XCTAssertFalse(silent.sendsReceipt)

        let normal = RoomOpenPlan(focusEventID: nil, silentOpen: false)
        XCTAssertTrue(normal.sendsReceipt)

        // A search hit shows one place but still sends a receipt when the user opens it normally.
        let search = RoomOpenPlan(focusEventID: "e", silentOpen: false)
        XCTAssertTrue(search.sendsReceipt)
    }
}

final class RoomSettingsMergeTests: XCTestCase {
    func testMergeKeepsARevocationAndUnionsBlocks() {
        let grant = Grant(name: "MCP", capabilities: [.contentRead], roomIDs: ["!a"], tokenHash: Data())
        var document = GrantDocument(grants: [grant], neverRoomIDs: ["!lokal"],
                                     roomCategories: ["!a": .private],
                                     roomSettingsUpdatedAt: Date(timeIntervalSince1970: 100))
        // A revocation landed while syncNow waited for the server. It must not come back.
        document.grants.removeAll()
        let remote = SharedRoomSettings(roomCategories: ["!a": .private, "!b": .private],
                                        neverRoomIDs: ["!weit"], assistantExcludedRoomIDs: ["!a"],
                                        assistantExclusionsUpdatedAt: Date(timeIntervalSince1970: 150),
                                        updatedAt: Date(timeIntervalSince1970: 200))
        XCTAssertTrue(RoomSettingsMerge.apply(remote, to: &document))
        XCTAssertTrue(document.grants.isEmpty)
        XCTAssertEqual(document.neverRoomIDs, ["!lokal", "!weit"])
        // N16: the assistant's exclusions are a preference of the newer device, not a block.
        XCTAssertEqual(document.assistantExcludedRoomIDs, ["!a"])
        XCTAssertEqual(document.roomSettingsUpdatedAt, Date(timeIntervalSince1970: 200))
    }

    func testOlderRemoteDoesNotApply() {
        var document = GrantDocument(roomCategories: ["!a": .private],
                                     roomSettingsUpdatedAt: Date(timeIntervalSince1970: 300))
        let remote = SharedRoomSettings(roomCategories: ["!a": .business], neverRoomIDs: [],
                                        assistantExcludedRoomIDs: ["!a"], updatedAt: Date(timeIntervalSince1970: 200))
        XCTAssertFalse(RoomSettingsMerge.apply(remote, to: &document))
        XCTAssertEqual(document.category(of: "!a"), .private)
    }
}

/// N16: the assistant's exclusions travel as account data. A device without exclusion state must never empty them.
final class AssistantExclusionsMergeTests: XCTestCase {
    private func shared(_ document: GrantDocument, updatedAt: Date? = nil) -> SharedRoomSettings {
        SharedRoomSettings(roomCategories: document.roomCategories,
                           neverRoomIDs: Array(document.neverRoomIDs).sorted(),
                           assistantExcludedRoomIDs: Array(document.assistantExcludedRoomIDs).sorted(),
                           assistantExclusionsUpdatedAt: document.assistantExclusionsUpdatedAt,
                           updatedAt: updatedAt ?? document.roomSettingsUpdatedAt ?? .distantPast)
    }

    func testAFreshDeviceWithoutExclusionStateDoesNotWipeTheList() {
        let alt = Date(timeIntervalSince1970: 1_760_000_000)
        var a = GrantDocument(assistantExcludedRoomIDs: ["!x"], assistantExclusionsUpdatedAt: alt)
        a.roomSettingsUpdatedAt = alt

        // A fresh installation that just migrated: no exclusions, no stamp of its own.
        var fresh = GrantDocument()
        fresh.roomSettingsUpdatedAt = alt.addingTimeInterval(60)
        // B publishes and A takes it over: the exclusion stays.
        XCTAssertTrue(RoomSettingsMerge.apply(shared(fresh), to: &a))
        XCTAssertEqual(a.assistantExcludedRoomIDs, ["!x"])
    }

    func testADeliberateChangeTravelsAfterTheDevicesMet() {
        let alt = Date(timeIntervalSince1970: 1_760_000_000)
        var a = GrantDocument(assistantExcludedRoomIDs: ["!x"], assistantExclusionsUpdatedAt: alt)
        a.roomSettingsUpdatedAt = alt
        var b = GrantDocument()
        b.roomSettingsUpdatedAt = alt
        // A publishes with its own, newer account-data stamp.
        XCTAssertTrue(RoomSettingsMerge.apply(shared(a, updatedAt: alt.addingTimeInterval(10)), to: &b))
        XCTAssertEqual(b.assistantExcludedRoomIDs, ["!x"])
        XCTAssertEqual(b.assistantExclusionsUpdatedAt, alt)

        b.assistantExcludedRoomIDs.insert("!y")
        b.assistantExclusionsUpdatedAt = alt.addingTimeInterval(120)
        XCTAssertTrue(RoomSettingsMerge.apply(shared(b, updatedAt: alt.addingTimeInterval(130)), to: &a))
        XCTAssertEqual(a.assistantExcludedRoomIDs, ["!x", "!y"])
    }

    func testAnOlderExclusionStateDoesNotOverwriteANewerOne() {
        let alt = Date(timeIntervalSince1970: 1_760_000_000)
        var a = GrantDocument(assistantExcludedRoomIDs: ["!x", "!y"], assistantExclusionsUpdatedAt: alt.addingTimeInterval(120))
        var b = GrantDocument(assistantExcludedRoomIDs: ["!x"], assistantExclusionsUpdatedAt: alt)
        b.roomSettingsUpdatedAt = alt.addingTimeInterval(600)
        XCTAssertTrue(RoomSettingsMerge.apply(shared(b), to: &a))
        XCTAssertEqual(a.assistantExcludedRoomIDs, ["!x", "!y"])
    }
}

final class RoomSettingsSyncTests: XCTestCase {
    func testRoundTripThroughTheCode() async throws {
        let first = RoomSettingsSync(secrets: MemorySecretStorage())
        let created = await first.createKey()
        let code = try XCTUnwrap(created)
        let settings = SharedRoomSettings(roomCategories: ["!a": .private, "!b": .business],
                                          neverRoomIDs: ["!b"], assistantExcludedRoomIDs: ["!a"],
                                          updatedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let sealed = await first.seal(settings)
        let payload = try XCTUnwrap(sealed)
        XCTAssertFalse(payload.contains("!a"), "ciphertext must not carry a room id")

        // The second device takes the code and can read the same ciphertext.
        let second = RoomSettingsSync(secrets: MemorySecretStorage())
        let accepted = await second.setKey(code)
        XCTAssertTrue(accepted)
        let opened = await second.open(payload)
        XCTAssertEqual(opened, settings)
    }

    func testWrongKeyCannotRead() async throws {
        let first = RoomSettingsSync(secrets: MemorySecretStorage())
        _ = await first.createKey()
        let sealed = await first.seal(SharedRoomSettings(roomCategories: ["!a": .private], neverRoomIDs: [],
                                                         assistantExcludedRoomIDs: ["!a"]))
        let payload = try XCTUnwrap(sealed)
        let second = RoomSettingsSync(secrets: MemorySecretStorage())
        _ = await second.createKey()
        let opened = await second.open(payload)
        XCTAssertNil(opened)
    }

    func testMalformedCodeChangesNothing() async {
        let store = RoomSettingsSync(secrets: MemorySecretStorage())
        let accepted = await store.setKey("kein-code")
        XCTAssertFalse(accepted)
        let has = await store.hasKey()
        XCTAssertFalse(has)
    }

    func testSignOutRemovesTheKey() async {
        let secrets = MemorySecretStorage()
        let store = RoomSettingsSync(secrets: secrets)
        _ = await store.createKey()
        await store.reset()
        let has = await store.hasKey()
        XCTAssertFalse(has)
    }
}
