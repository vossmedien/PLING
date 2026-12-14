import Foundation
import Testing
@testable import MNMatrix

/// The debug fallback and the matrix folder live under the old storage name on purpose. The bundle is called
/// Pling.app now; the path must not follow that name, or an update would look like a fresh install.
@Suite struct MatrixAblageTests {
    @Test func derDebugRueckfallBleibtUnterMessingNo() {
        let pfad = KeychainSessionStore.debugFallbackURL?.path
        #expect(pfad?.hasSuffix("/Library/Application Support/MessingNo/session-debug.json") == true)
        #expect(pfad?.contains("Pling") == false)
    }
}
