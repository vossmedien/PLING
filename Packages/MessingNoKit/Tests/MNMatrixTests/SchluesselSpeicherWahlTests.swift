import Foundation
import MNAccess
import Testing
@testable import MNMatrix

/// The Matrix side of the one storage choice: a test or lab process gets memory, never the user's keychain.
@Suite struct SchluesselSpeicherWahlTests {
    @Test func derTestprozessBekommtEinenArbeitsspeicher() {
        #expect(SchluesselSpeicher.sitzung() is MemorySessionStore)
        #expect(SchluesselSpeicher.erweiterung() is MemoryExtensionKeychain)
        #expect(!SchluesselSpeicher.istEcht)
    }

    @Test func dieGewaehlteSitzungsablageBleibtImTestProzessLokal() throws {
        let store = SchluesselSpeicher.sitzung()
        let session = StoredSession(homeserverURL: "https://labor.example", userID: "@labor:labor.example",
                                    deviceID: "LABOR1", accessToken: "erfunden", refreshToken: nil)
        try store.save(session)
        #expect(store.load() == session)
        store.clear()
        #expect(store.load() == nil)
    }

    /// H3: `MN_LAB_SECRETS` alone must not turn an ordinary test with the user's real home into a lab; only a
    /// deliberate lab run may pick the file-backed store.
    @Test func derLaborSchalterWirktNurInDerLaborumgebung() {
        #expect(!SchluesselSpeicher.laborSchalterErlaubt(SchluesselSpeicher.Umgebung(bundleID: nil)))
        #expect(SchluesselSpeicher.laborSchalterErlaubt(SchluesselSpeicher.Umgebung(bundleID: nil, laborUmgebung: true)))
        #expect(SchluesselSpeicher.laborSchalterErlaubt(
            SchluesselSpeicher.Umgebung(bundleID: nil, argumente: ["--szene", "hover"])))
        let speicher = SchluesselSpeicher.geheimerSpeicher(service: "org.example.pling.assistant")
        #expect(!(speicher is DateiSecretStorage))
    }
}
