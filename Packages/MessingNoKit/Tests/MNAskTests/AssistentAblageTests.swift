import Foundation
import Testing
@testable import MNAsk

/// The assistant keeps its history in the same folder after the bundle was renamed to Pling.app: a rename must
/// never hide the stored chats or start a second, empty history.
@Suite struct AssistentAblageTests {
    @Test func derAssistentBleibtUnterMessingNo() {
        let ordner = AssistantPaths.standard.directory.path
        #expect(ordner.hasSuffix("/Library/Application Support/MessingNo/assistant"))
        #expect(!ordner.contains("Pling"))
    }
}
