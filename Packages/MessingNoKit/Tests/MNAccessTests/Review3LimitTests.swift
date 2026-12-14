import CryptoKit
import Foundation
import Testing
@testable import MNAccess

/// Pause lifetime, persistence and cache invalidation after the review of the assistant.
final class ReviewClock: @unchecked Sendable {
    var date: Date
    init(_ date: Date) { self.date = date }
}

@Suite struct Review3LimitTests {
    @Test func mcPPauseStaysUntilResume() async {
        let clock = ReviewClock(Date(timeIntervalSince1970: 1_800_000_000))
        let ledger = LimitLedger(configuration: LimitConfiguration(perCallMessages: 10, clientPerHour: 1_000,
                                                                   clientPerDay: 10_000, roomPerHour: 1_000,
                                                                   pauseLifetime: 0),
                                 now: { clock.date })
        let client = UUID()
        let first = await ledger.reserve(clientID: client, roomID: "!a", messages: 11)
        #expect(first == .denied(reason: "Aufrufgrenze", paused: true))
        clock.date = clock.date.addingTimeInterval(16 * 60)
        let later = await ledger.reserve(clientID: client, roomID: "!a", messages: 1)
        #expect(later == .denied(reason: "Aufrufgrenze", paused: true))
        await ledger.resume(client)
        let resumed = await ledger.reserve(clientID: client, roomID: "!a", messages: 1)
        #expect(resumed == .allowed)
    }

    @Test func assistantPauseExpiresAfterFifteenMinutes() async {
        let clock = ReviewClock(Date(timeIntervalSince1970: 1_800_000_000))
        let configuration = LimitConfiguration.assistant
        let ledger = LimitLedger(configuration: configuration, now: { clock.date })
        let client = UUID()
        _ = await ledger.reserve(clientID: client, roomID: "!a", messages: configuration.perCallMessages + 1)
        clock.date = clock.date.addingTimeInterval(16 * 60)
        let later = await ledger.reserve(clientID: client, roomID: "!a", messages: 1)
        #expect(later == .allowed)
    }

    @Test func assistantBudgetSurvivesARestart() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mna-limits-\(UUID().uuidString)", isDirectory: true)
        let secrets = MemorySecretStorage()
        let persistence = LimitPersistence(directory: directory, secrets: secrets)
        let client = UUID()
        let first = LimitLedger(configuration: .assistant, persistence: persistence)
        _ = await first.reserve(clientID: client, roomID: "!a", messages: 12)
        await first.settle(clientID: client, roomID: "!a", reserved: 12, delivered: 12, bytes: 0)

        let second = LimitLedger(configuration: .assistant, persistence: persistence)
        let status = await second.status(clientID: client)
        #expect(status.usedThisHour == 12)
    }

    @Test func resetRemovesTheOldAccountsBudgetAndFile() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mna-limits-\(UUID().uuidString)", isDirectory: true)
        let secrets = MemorySecretStorage()
        let persistence = LimitPersistence(directory: directory, secrets: secrets)
        let client = UUID()
        let ledger = LimitLedger(configuration: .assistant, persistence: persistence)
        _ = await ledger.reserve(clientID: client, roomID: "!a", messages: 12)
        await ledger.settle(clientID: client, roomID: "!a", reserved: 12, delivered: 12, bytes: 0)
        await ledger.reset()
        let afterReset = await ledger.status(clientID: client)
        #expect(afterReset.usedThisHour == 0)
        let reopened = LimitLedger(configuration: .assistant, persistence: persistence)
        let fresh = await reopened.status(clientID: client)
        #expect(fresh.usedThisHour == 0)
    }

    @Test func invalidateAfterExternalResetDoesNotResurrectGrants() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mna-grants-\(UUID().uuidString)", isDirectory: true)
        let secrets = MemorySecretStorage()
        let store = GrantStore(directory: directory, secrets: secrets)
        _ = try await store.mutate { document in
            let grant = Grant(name: "MCP", capabilities: [.contentRead], roomIDs: ["!a"], tokenHash: Data())
            document.grants.append(grant)
            document.assistantSwitches.enabled = true
        }
        // Sign-out deletes the file and the key through another instance.
        let cleanup = GrantStore(directory: directory, secrets: secrets)
        try await cleanup.reset()

        // The old instance must drop its cache; the next write starts empty, not with the old grants.
        await store.invalidate()
        _ = try await store.mutate { document in
            document.assistantSwitches.voiceInAnswers = true
        }
        let document = try await store.document()
        #expect(document.grants.isEmpty)
        #expect(!document.assistantSwitches.enabled)
        #expect(document.assistantSwitches.voiceInAnswers)
    }
}
