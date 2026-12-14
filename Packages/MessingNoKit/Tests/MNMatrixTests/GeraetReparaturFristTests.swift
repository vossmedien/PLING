import Foundation
import Testing
import MNTestSupport
@testable import MNMatrix

/// #54: fetching the password from another app must not leave the mismatch message without its repair section.
@MainActor @Suite(.timeLimit(.minutes(1))) struct GeraetReparaturFristTests {
    private let name = Testsuite.name("messingno.tests.reparaturfrist")

    private func inboxMitAbweichung() -> InboxModel {
        let inbox = InboxModel(store: MemorySessionStore(nil),
                               dataDirectory: FileManager.default.temporaryDirectory
                                   .appendingPathComponent("mn-reparaturfrist-\(UUID().uuidString)"),
                               defaults: Testsuite.defaults(name: name),
                               extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                               signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                              removeTemporaryMedia: {}))
        inbox.showLabDeviceKeyMismatch(KeySetupStatus(deviceID: "LABORGERAET", identity: .verified,
                                                      crossSigning: .deviceUnsigned, backup: .enabled,
                                                      recovery: .enabled, backupOnServer: true))
        return inbox
    }

    @Test func rueckkehrInnerhalbDerFristBehaeltDieReparatur() {
        defer { Testsuite.entferne(name) }
        let inbox = inboxMitAbweichung()
        inbox.pendingRecoveryKeyLaeuftAb(nach: .seconds(180))
        #expect(inbox.pendingKeyAblaufLaeuft, "der App-Wechsel startet die Frist")
        inbox.pendingRecoveryKeyBleibt()
        #expect(!inbox.pendingKeyAblaufLaeuft, "die Rückkehr beendet sie")
        #expect(inbox.deviceKeyMismatch, "der Abschnitt zum Neuaufsetzen bleibt")
        #expect(inbox.canRebuildWithPendingKey)
        #expect(inbox.keySetupError == InboxModel.deviceKeyMismatchText)
    }

    @Test func nachAblaufFuehrtDieMeldungZurueckZumSchluessel() async {
        defer { Testsuite.entferne(name) }
        let inbox = inboxMitAbweichung()
        inbox.pendingRecoveryKeyLaeuftAb(nach: .zero)
        #expect(await Warten.bis { !inbox.deviceKeyMismatch })
        #expect(!inbox.canRebuildWithPendingKey, "der Schlüssel ist verworfen")
        #expect(!inbox.pendingKeyAblaufLaeuft)
        #expect(inbox.keySetupError == InboxModel.repairKeyExpiredText, "keine verwaiste Abweichungsmeldung")
    }

    @Test func verlassenDerSeiteVerwirftSofortUndBeendetDieFrist() {
        defer { Testsuite.entferne(name) }
        let inbox = inboxMitAbweichung()
        inbox.pendingRecoveryKeyLaeuftAb(nach: .seconds(180))
        inbox.discardPendingRecoveryKey()
        #expect(!inbox.pendingKeyAblaufLaeuft)
        #expect(!inbox.deviceKeyMismatch)
        #expect(!inbox.canRebuildWithPendingKey)
        #expect(inbox.keySetupError == InboxModel.repairKeyExpiredText)
    }

    @Test func ohneAbweichungStartetKeineFrist() {
        defer { Testsuite.entferne(name) }
        let inbox = inboxMitAbweichung()
        inbox.discardPendingRecoveryKey()
        inbox.pendingRecoveryKeyLaeuftAb(nach: .seconds(180))
        #expect(!inbox.pendingKeyAblaufLaeuft, "ohne offene Reparatur gibt es nichts zu halten")
    }
}
