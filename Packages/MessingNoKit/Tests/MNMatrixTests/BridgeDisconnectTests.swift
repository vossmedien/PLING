import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// Leaving a room confirms everything before it while the bridge login lives (docs/BRIDGE-WEG.md, finding E).
@MainActor @Suite struct BridgeDisconnectTests {
    private struct BridgeDown: Error {}

    private final class Steps {
        var log: [String] = []
        func logins(_ ids: [String]) -> () async throws -> [String] {
            { self.log.append("logins"); return ids }
        }
    }

    @Test func logsOutBeforeLeaving() async {
        let steps = Steps()
        let left = await InboxModel.disconnecting(bridge: (logins: steps.logins(["erste", "zweite"]), logout: { steps.log.append("logout \($0)") }),
                                                  leaveRooms: { steps.log.append("leave") })
        #expect(left)
        #expect(steps.log == ["logins", "logout erste", "logout zweite", "leave"])
    }

    @Test func aBridgeWithoutLoginLeavesTheRooms() async {
        let steps = Steps()
        let left = await InboxModel.disconnecting(bridge: (logins: steps.logins([]), logout: { _ in }), leaveRooms: { steps.log.append("leave") })
        #expect(left)
        #expect(steps.log == ["logins", "leave"])
    }

    @Test func noLeavingWhenTheLoginsCannotBeRead() async {
        let steps = Steps()
        let left = await InboxModel.disconnecting(bridge: (logins: { throw BridgeDown() }, logout: { _ in }),
                                                  leaveRooms: { steps.log.append("leave") })
        #expect(!left)
        #expect(steps.log.isEmpty)
    }

    @Test func noLeavingWhenOneLogoutFails() async {
        let steps = Steps()
        let left = await InboxModel.disconnecting(bridge: (logins: steps.logins(["erste", "zweite"]), logout: { login in
            steps.log.append("logout \(login)")
            if login == "zweite" { throw BridgeDown() }
        }), leaveRooms: { steps.log.append("leave") })
        #expect(!left)
        #expect(steps.log == ["logins", "logout erste", "logout zweite"])
    }

    @Test func noLeavingWithoutAClient() async {
        let steps = Steps()
        let left = await InboxModel.disconnecting(bridge: nil, leaveRooms: { steps.log.append("leave") })
        #expect(!left)
        #expect(steps.log.isEmpty)
    }

    /// Without a session `provisioning` gives no client, the same way the app reaches this for a bridge without one.
    @Test func aFailedDisconnectKeepsTheServiceAndSaysSo() async throws {
        let defaults = Testsuite.defaults("disconnect")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let inbox = InboxModel(store: Self.EmptyStore(), dataDirectory: directory, defaults: defaults,
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {}, removeTemporaryMedia: {}))
        inbox.markBridgeConnected(.discord)
        await inbox.disconnect(.discord)
        #expect(inbox.isBridgeConnected(.discord))
        #expect(inbox.errorMessage?.contains("Discord") == true)
    }

    private struct EmptyStore: SessionStore {
        func load() -> StoredSession? { nil }
        func save(_ session: StoredSession) throws {}
        func clear() {}
    }
}

@MainActor @Suite struct ReadReceiptCounterTests {
    @Test func countsPerTriggerOnly() {
        let counter = ReadReceiptCounter()
        counter.record(.chatOpened)
        counter.record(.chatOpened)
        counter.record(.markedAllRead)
        #expect(counter.counts == [.chatOpened: 2, .markedAllRead: 1])
    }
}
