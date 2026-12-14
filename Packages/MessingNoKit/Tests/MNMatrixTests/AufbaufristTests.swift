import Foundation
import Testing
@testable import MNMatrix

@MainActor @Suite struct AufbaufristTests {
    struct Fehler: Error {}
    final class Zaehler: @unchecked Sendable { var n = 0 }

    @Test func einVorUebergangigerFehlerWirdWiederholt() async throws {
        var versuche = 0
        let wert = try await Aufbaufrist.bauen(frist: .seconds(300), takt: .milliseconds(5)) { () async throws -> Int in
            versuche += 1
            if versuche < 3 { throw Fehler() }
            return 42
        }
        #expect(wert == 42 && versuche == 3)
    }

    @Test func einAnhaltenderFehlerKommtNachDerFristHeraus() async {
        let z = Zaehler()
        await #expect(throws: Fehler.self) {
            try await Aufbaufrist.bauen(frist: .milliseconds(60), takt: .milliseconds(10)) { () async throws -> Int in
                z.n += 1
                throw Fehler()
            }
        }
        #expect(z.n > 1)
    }

    @Test func einVerlassenerChatWiederholtNicht() async {
        let z = Zaehler()
        await #expect(throws: Fehler.self) {
            try await Aufbaufrist.bauen(frist: .seconds(300), takt: .milliseconds(10), abgebrochen: { true }) { () async throws -> Int in
                z.n += 1
                throw Fehler()
            }
        }
        #expect(z.n == 1)
    }
}
