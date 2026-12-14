import Foundation
import Testing
@testable import MNCockpit
import MNCockpitLab

/// A device added later cannot decrypt the room's older events; the service announces every known conversation
/// once per start so its list is not empty.
struct CockpitAnkuendigungTests {
    @Test("Der Dienst kündigt jedes bekannte Gespräch als Meta an")
    func everyKnownConversationIsAnnounced() async {
        let store = CockpitStore(paths: CockpitPaths(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("cockpit-ankuendigung-\(UUID().uuidString)")), secrets: MemorySecretStorage())
        await store.mutate {
            $0.ensureConversation(.orchestrator)
            $0.ensureConversation(.session("S1"), title: "Wetter-App")
        }
        let engine = CockpitEngine(store: store, port: CockpitDemo.cockpit())
        let entries = await engine.conversationAnnouncements().compactMap { outbound -> CockpitMetaEvent? in
            if case .meta(let meta) = outbound { return meta }
            return nil
        }
        #expect(entries.count == 2)
        #expect(entries.contains { $0.title == "Projekt unbekannt" && $0.subtitle == "Wetter-App" })
        #expect(entries.contains { $0.conversation == .orchestrator })
    }

    @Test("N11: Gespeicherte Bezeichnungen mit Pfad oder ID gehen beim Start gefiltert hinaus")
    func storedAddressesAreFiltered() async throws {
        let store = CockpitStore(paths: CockpitPaths(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("cockpit-ankuendigung-\(UUID().uuidString)")), secrets: MemorySecretStorage())
        let path = CockpitConversationID.session("00000058-0000-4000-8000-0000000000a1")
        let oldGoal = CockpitConversationID.session("00000058-0000-4000-8000-0000000000a2")
        let lastAt = Date(timeIntervalSince1970: 1_790_000_000)
        await store.mutate { state in
            state.conversations[path.rawValue] = CockpitConversation(id: path, title: "Sternenkarte",
                                                                     subtitle: "/Volumes/Labor/sternenkarte lesen",
                                                                     lastAt: lastAt)
            // Before #58 the raw goal was the title, without subtitle.
            state.conversations[oldGoal.rawValue] = CockpitConversation(id: oldGoal, title: "Delegation b2fa84a5 prüfen",
                                                                        lastAt: lastAt)
        }
        let engine = CockpitEngine(store: store, port: CockpitDemo.cockpit())
        let entries = await engine.conversationAnnouncements().compactMap { outbound -> CockpitMetaEvent? in
            if case .meta(let meta) = outbound { return meta }
            return nil
        }
        let time = lastAt.formatted(.dateTime.hour().minute())
        let first = try #require(entries.first { $0.conversation == path })
        #expect(first.subtitle == "Sternenkarte · \(time)")
        let second = try #require(entries.first { $0.conversation == oldGoal })
        #expect(second.title == "Projekt unbekannt")
        #expect(second.subtitle == "Projekt unbekannt · \(time)")
        #expect(entries.allSatisfy { !($0.subtitle ?? "").contains("/Volumes") && !($0.subtitle ?? "").contains("b2fa84a5") })
    }
}
