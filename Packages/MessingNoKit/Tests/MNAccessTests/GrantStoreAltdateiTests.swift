import CryptoKit
import Foundation
import Testing
@testable import MNAccess

/// A signed file outlives a build. A field a later build added must not lock the store ("Datei nicht lesbar"), while a
/// changed payload still fails the signature.
@Suite struct GrantStoreAltdateiTests {
    private func verzeichnis() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Rewrites the stored payload without `assistantSwitches` and signs it the way an older build did.
    private func alteFassung(in store: GrantStore, secrets: MemorySecretStorage, signieren: Bool) throws {
        let datei = try Data(contentsOf: store.fileURL)
        var huelle = try #require(try JSONSerialization.jsonObject(with: datei) as? [String: Any])
        let kodiert = try #require(huelle["payload"] as? String)
        let nutzlast = try #require(Data(base64Encoded: kodiert))
        var dokument = try #require(try JSONSerialization.jsonObject(with: nutzlast) as? [String: Any])
        dokument.removeValue(forKey: "assistantSwitches")
        let alt = try JSONSerialization.data(withJSONObject: dokument, options: [.sortedKeys])
        huelle["payload"] = alt.base64EncodedString()
        if signieren {
            let schema = try #require(huelle["schema"] as? Int)
            let zaehler = try #require(huelle["counter"] as? Int)
            var signiert = Data("\(schema):\(zaehler):".utf8)
            signiert.append(alt)
            let geheim = try #require(secrets.read("grants.hmac"))
            let schluessel = SymmetricKey(data: geheim)
            huelle["hmac"] = Data(HMAC<SHA256>.authenticationCode(for: signiert, using: schluessel)).base64EncodedString()
        }
        try JSONSerialization.data(withJSONObject: huelle).write(to: store.fileURL)
    }

    @Test func fileWithoutAssistantSwitchesKeepsLoading() async throws {
        let secrets = MemorySecretStorage(), ordner = try verzeichnis()
        let store = GrantStore(directory: ordner, secrets: secrets)
        try await store.setEnabled(true)
        try alteFassung(in: store, secrets: secrets, signieren: true)

        let frisch = GrantStore(directory: ordner, secrets: secrets)
        let dokument = try await frisch.document()
        #expect(dokument.enabled)
        #expect(dokument.assistantSwitches == AssistantSwitches())
    }

    @Test func changedPayloadStaysLocked() async throws {
        let secrets = MemorySecretStorage(), ordner = try verzeichnis()
        let store = GrantStore(directory: ordner, secrets: secrets)
        try await store.setEnabled(true)
        try alteFassung(in: store, secrets: secrets, signieren: false)

        let frisch = GrantStore(directory: ordner, secrets: secrets)
        if case .locked = await frisch.state() {} else { Issue.record("changed payload was not locked") }
    }
}
