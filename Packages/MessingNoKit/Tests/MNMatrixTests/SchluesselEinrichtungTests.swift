import Foundation
import MatrixRustSDK
import Testing
import MNTestSupport
@testable import MNMatrix

struct RecoveryKeyTextTests {
    /// A key of the real length, built here instead of written down: a literal in the recovery key's format reads
    /// as a secret to the scanners, and this test only needs the shape.
    @Test func keepsARealKeyTogether() throws {
        let alphabet = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")
        let value = String((0..<48).map { alphabet[($0 * 7 + 3) % alphabet.count] })
        let grouped = stride(from: 0, to: 48, by: 4).map { start in
            String(value.dropFirst(start).prefix(4))
        }.joined(separator: " ")
        let key = try RecoveryKeyText.parse(grouped).get()
        #expect(key.value == value)
        #expect(key.grouped == grouped)
    }

    @Test func emptyIsItsOwnProblem() {
        #expect(RecoveryKeyText.parse("   ") == .failure(.empty))
    }

    @Test func shortKeysAreRejectedBeforeTheServer() {
        #expect(RecoveryKeyText.parse("abcd efgh ijkl mnop") == .failure(.tooShort))
    }

    @Test func controlCharactersAreRejected() {
        #expect(RecoveryKeyText.parse("abcdefghijklmnopqrstuvwx\u{7}") == .failure(.controlCharacters))
    }

    @Test func groupingNeverLeavesTheAlphabetEmpty() {
        let key = try! RecoveryKeyText.parse("abcdefghijklmnopqrstuvwxyz").get()
        #expect(key.grouped == "abcd efgh ijkl mnop qrst uvwx yz")
    }
}

struct KeySetupRulesTests {
    @Test func incompleteRecoveryNeedsTheKeyEvenWithoutServerBackup() {
        #expect(SchluesselEinrichtung.needsRecoveryKey(recovery: .incomplete, backupOnServer: false))
    }

    @Test func aBackupWithoutOpenedRecoveryNeedsTheKey() {
        #expect(SchluesselEinrichtung.needsRecoveryKey(recovery: .disabled, backupOnServer: true))
        #expect(SchluesselEinrichtung.needsRecoveryKey(recovery: .unknown, backupOnServer: true))
    }

    @Test func anOpenedRecoveryPassesTheGate() {
        #expect(!SchluesselEinrichtung.needsRecoveryKey(recovery: .enabled, backupOnServer: true))
        #expect(!SchluesselEinrichtung.needsRecoveryKey(recovery: .disabled, backupOnServer: false))
    }

    @Test func setupIsOnlyOfferedWithoutAnExistingBackup() {
        let fresh = KeySetupStatus(deviceID: "ABCDEF", crossSigning: .notSetUp, backup: .unknown,
                                   recovery: .disabled, backupOnServer: false)
        #expect(fresh.canSetUpRecovery)
        let legacy = KeySetupStatus(deviceID: "ABCDEF", crossSigning: .notSetUp, backup: .enabled,
                                    recovery: .disabled, backupOnServer: true)
        #expect(!legacy.canSetUpRecovery)
        #expect(legacy.needsRecoveryKey)
    }
}

struct KeySetupWordingTests {
    @Test func recoveryStatesMapOnce() {
        #expect(SchluesselEinrichtung.recoveryState(.enabled) == .enabled)
        #expect(SchluesselEinrichtung.recoveryState(.disabled) == .disabled)
        #expect(SchluesselEinrichtung.recoveryState(.incomplete) == .incomplete)
        #expect(SchluesselEinrichtung.recoveryState(.unknown) == .unknown)
    }

    @Test func backupStatesMapOnce() {
        #expect(SchluesselEinrichtung.backupState(.enabled) == .enabled)
        #expect(SchluesselEinrichtung.backupState(.creating) == .creating)
        #expect(SchluesselEinrichtung.backupState(.enabling) == .creating)
        #expect(SchluesselEinrichtung.backupState(.resuming) == .creating)
        #expect(SchluesselEinrichtung.backupState(.downloading) == .downloading)
        #expect(SchluesselEinrichtung.backupState(.disabling) == .disabled)
        #expect(SchluesselEinrichtung.backupState(.unknown) == .unknown)
    }

    @Test func aFailedKeySaysWhatToDoWithoutRepeatingTheKey() {
        let text = SchluesselEinrichtung.errorText(RecoveryError.Import(errorMessage: "bad key"))
        #expect(text.contains("passt nicht"))
        #expect(!text.contains("bad key"))
    }

    @Test func everyRecoveryErrorHasItsOwnSentence() {
        let texts = [
            SchluesselEinrichtung.errorText(RecoveryError.BackupExistsOnServer),
            SchluesselEinrichtung.errorText(RecoveryError.SecretStorage(errorMessage: "x")),
            SchluesselEinrichtung.errorText(RecoveryError.Import(errorMessage: "x")),
        ]
        #expect(Set(texts).count == texts.count)
        #expect(texts.allSatisfy { !$0.isEmpty })
        #expect(SchluesselEinrichtung.errorText(NSError(domain: "x", code: 1)).contains("nicht geklappt"))
    }

    @Test func progressWordsNeverCarryAKey() {
        let texts = [
            SchluesselEinrichtung.progressText(.starting),
            SchluesselEinrichtung.progressText(.creatingBackup),
            SchluesselEinrichtung.progressText(.creatingRecoveryKey),
            SchluesselEinrichtung.progressText(.backingUp(backedUpCount: 2, totalCount: 4)),
            SchluesselEinrichtung.progressText(.roomKeyUploadError),
            SchluesselEinrichtung.progressText(.done(recoveryKey: "GEHEIM")),
        ]
        #expect(!texts.joined().contains("GEHEIM"))
    }
}

struct RecoveryGateStoreTests {
    @Test func gateSurvivesTheDecisionWindow() {
        let name = Testsuite.name("messingno.gate.test")
        let defaults = Testsuite.defaults(name: name)
        defer { Testsuite.entferne(name) }
        #expect(!RecoveryGateStore.pending(userID: "@a:b", deviceID: "DEV", defaults: defaults))
        // The login flow persists "true" before asking the server; a quit here must keep the gate.
        RecoveryGateStore.set(true, userID: "@a:b", deviceID: "DEV", defaults: defaults)
        #expect(RecoveryGateStore.pending(userID: "@a:b", deviceID: "DEV", defaults: defaults))
        #expect(!RecoveryGateStore.pending(userID: "@a:b", deviceID: "OTHER", defaults: defaults))
        // A clear "no backup" or an explicit decision clears it.
        RecoveryGateStore.set(false, userID: "@a:b", deviceID: "DEV", defaults: defaults)
        #expect(!RecoveryGateStore.pending(userID: "@a:b", deviceID: "DEV", defaults: defaults))
    }
}

struct RecoveryResetTests {
    @Test func everyResetPathNamesWhatIsLost() {
        #expect(RecoveryResetPath.allCases.count == 3)
        #expect(RecoveryResetPath.newKey.warning.contains("Sicherung bleiben"))
        #expect(RecoveryResetPath.withOldKey.warning.contains("mitgesichert"))
        #expect(RecoveryResetPath.identity.warning.contains("gelöscht"))
        #expect(RecoveryResetPath.identity.warning.contains("verloren"))
    }

    @Test func resetIsOfferedInEveryDeviceState() {
        for recovery in [KeyRecoveryState.unknown, .disabled, .enabled, .incomplete] {
            let status = KeySetupStatus(deviceID: "ABC", crossSigning: .unknown, backup: .unknown,
                                        recovery: recovery, backupOnServer: false)
            #expect(status.canResetRecovery)
        }
    }
}

#if DEBUG
@MainActor
struct ResetIdentityGuardTests {
    private struct LeererSpeicher: SessionStore {
        func load() -> StoredSession? { nil }
        func save(_ session: StoredSession) throws {}
        func clear() {}
    }

    @Test func wrongPasswordDoesNotReset() async {
        let inbox = InboxModel(store: LeererSpeicher(),
                               dataDirectory: FileManager.default.temporaryDirectory
                                   .appendingPathComponent("mn-reset-test-\(UUID().uuidString)"),
                               defaults: Testsuite.defaults("reset-guard"))
        // Fake only the throwaway login at the client boundary. The reset flow itself is the real one.
        inbox.passwordLoginCheck = { _ in false }
        #expect(await inbox.resetIdentity(password: "falsch") == false)
        #expect(inbox.keySetupError?.contains("stimmt nicht") == true)
    }
}
#endif
