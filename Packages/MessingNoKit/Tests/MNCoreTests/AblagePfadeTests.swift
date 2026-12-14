import Foundation
import Testing
@testable import MNCore

/// The stored data keeps its own folder, not the bundle's name. Renaming the bundle to Pling.app must not move,
/// empty or duplicate the user's accounts: the path stays `~/Library/Application Support/MessingNo/accounts.json`.
@Suite struct AblagePfadeTests {
    @Test func dieKontenLiegenWeiterUnterMessingNo() {
        let pfad = FileAccountRepository.standard().fileURL.path
        #expect(pfad.hasSuffix("/Library/Application Support/MessingNo/accounts.json"))
        // The visible name is Pling; the storage folder is not derived from it.
        #expect(!pfad.contains("Pling"))
    }
}
