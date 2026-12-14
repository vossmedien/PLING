import MNAccess
import CryptoKit
import Foundation
import MatrixRustSDK
import Testing
import MNTestSupport
@testable import MNMatrix

/// A scripted stand-in for the SDK: the state the page reads and the imports it performs, without a homeserver.
final class FakeKeyStateSource: KeyStateSource, @unchecked Sendable {
    private let lock = NSLock()
    private var current: VerificationState
    private var planned: [VerificationState]
    private let identityResult: Result<OwnIdentityState?, Error>
    private var imported = 0
    private var waited = 0
    private var reads = 0
    private var refreshed = 0
    var failAtImport: Int?

    init(current: VerificationState, planned: [VerificationState] = [],
         identity: Result<OwnIdentityState?, Error> = .success(nil)) {
        self.current = current
        self.planned = planned
        self.identityResult = identity
    }

    func verificationState() -> VerificationState { lock.withLock { current } }

    func ownIdentity() async throws -> OwnIdentityState? {
        lock.withLock { reads += 1 }
        return try identityResult.get()
    }

    func importRecovery(recoveryKey: String) async throws {
        let index = lock.withLock { imported += 1; return imported }
        if failAtImport == index { throw TestKeyError.importFailed }
        lock.withLock { if !planned.isEmpty { current = planned.removeFirst() } }
    }

    func waitForInitialization() async { lock.withLock { waited += 1 } }

    func refreshOwnDevice() async { lock.withLock { refreshed += 1 } }

    var imports: Int { lock.withLock { imported } }
    var waits: Int { lock.withLock { waited } }
    var identityReads: Int { lock.withLock { reads } }
    var refreshes: Int { lock.withLock { refreshed } }
}

enum TestKeyError: Error {
    case importFailed
}

/// The state rule over the wrapper: a failed read is `unknown`, not "not set up"; a signed device stays signed.
struct KeyStateSnapshotTests {
    @Test func aFailedIdentityReadStaysUnknown() async {
        let source = FakeKeyStateSource(current: .unverified, identity: .failure(TestKeyError.importFailed))
        let snapshot = await KeyStateRules.snapshot(source)
        #expect(snapshot.identity == .unknown)
        #expect(snapshot.crossSigning == .unknown)
    }

    @Test func aSignedDeviceDoesNotDependOnTheIdentityRead() async {
        let missing = FakeKeyStateSource(current: .verified, identity: .failure(TestKeyError.importFailed))
        let empty = FakeKeyStateSource(current: .verified, identity: .success(nil))
        let untrusted = FakeKeyStateSource(
            current: .verified,
            identity: .success(OwnIdentityState(isVerified: false, hasViolation: true)))
        #expect(await KeyStateRules.snapshot(missing).crossSigning == .verified)
        #expect(await KeyStateRules.snapshot(empty).crossSigning == .verified)
        #expect(await KeyStateRules.snapshot(untrusted).crossSigning == .verified)
    }

    @Test func aServerConfirmedEmptyIdentityIsNotSetUp() async {
        let source = FakeKeyStateSource(current: .unverified, identity: .success(nil))
        let snapshot = await KeyStateRules.snapshot(source)
        #expect(snapshot.lookup == .none)
        #expect(snapshot.identity == .notSetUp)
        #expect(snapshot.crossSigning == .notSetUp)
    }

    @Test func aLocalEmptyStoreAsksTheServerOnce() async {
        let local = FakeKeyStateSource(current: .unverified, identity: .success(nil))
        let server = FakeKeyStateSource(
            current: .unverified,
            identity: .success(OwnIdentityState(isVerified: true, hasViolation: false)))
        let snapshot = await KeyStateRules.load(local: local, server: server)
        #expect(local.identityReads == 1)
        #expect(server.identityReads == 1)
        #expect(snapshot.lookup == .found)
        #expect(snapshot.identity == .verified)
        #expect(snapshot.crossSigning == .deviceUnsigned)
    }

    @Test func aFilledLocalStoreDoesNotAskTheServer() async {
        let local = FakeKeyStateSource(
            current: .unverified,
            identity: .success(OwnIdentityState(isVerified: true, hasViolation: false)))
        let server = FakeKeyStateSource(current: .unverified, identity: .success(nil))
        let snapshot = await KeyStateRules.load(local: local, server: server)
        #expect(local.identityReads == 1)
        #expect(server.identityReads == 0)
        #expect(snapshot.identity == .verified)
    }

    @Test func anUnreachableServerAfterALocalEmptyStoreStaysUnknown() async {
        let local = FakeKeyStateSource(current: .unverified, identity: .success(nil))
        let server = FakeKeyStateSource(current: .unverified, identity: .failure(TestKeyError.importFailed))
        let snapshot = await KeyStateRules.load(local: local, server: server)
        #expect(snapshot.lookup == .failed)
        #expect(snapshot.identity == .unknown)
        #expect(snapshot.crossSigning == .unknown)
    }

    @Test func aConfirmedIdentityWithAnUnsignedDeviceIsItsOwnState() async {
        let source = FakeKeyStateSource(
            current: .unverified,
            identity: .success(OwnIdentityState(isVerified: true, hasViolation: false)))
        let snapshot = await KeyStateRules.snapshot(source)
        #expect(snapshot.identity == .verified)
        #expect(snapshot.crossSigning == .deviceUnsigned)
    }

    @Test func anUnknownDeviceStaysUnknownEvenWithAnIdentity() async {
        let source = FakeKeyStateSource(
            current: .unknown,
            identity: .success(OwnIdentityState(isVerified: true, hasViolation: false)))
        let snapshot = await KeyStateRules.snapshot(source)
        #expect(snapshot.crossSigning == .unknown)
    }

    @Test func aViolationIsItsOwnIdentityState() async {
        let source = FakeKeyStateSource(
            current: .unverified,
            identity: .success(OwnIdentityState(isVerified: false, hasViolation: true)))
        let snapshot = await KeyStateRules.snapshot(source)
        #expect(snapshot.identity == .violation)
    }
}

/// The two import steps: the gate repeat only runs without a signature, and an error is not swallowed.
struct RecoveryImportTests {
    @Test func openingTheRecoverySignsAnUnsignedDevice() async throws {
        let source = FakeKeyStateSource(current: .unverified, planned: [.verified])
        let result = try await KeyStateRules.applyRecoveryKey("test-key", to: source)
        #expect(result == .signed)
        #expect(source.imports == 1)
        #expect(source.waits == 1)
        #expect(source.refreshes == 0)
        #expect(source.verificationState() == .verified)
    }

    /// The second import is not a blind repeat: the store is refreshed from the server first, because a stale copy
    /// of the own device is what keeps the signature away.
    @Test func theRetryRefreshesTheOwnDeviceFromTheServer() async throws {
        let source = FakeKeyStateSource(current: .unverified, planned: [.unverified, .verified])
        let result = try await KeyStateRules.applyRecoveryKey("test-key", to: source)
        #expect(result == .signed)
        #expect(source.imports == 2)
        #expect(source.refreshes == 1)
    }

    /// When the device keys differ from the server's copy, no import can sign the device. The caller must hear that
    /// instead of a success it cannot keep.
    @Test func aDeviceThatStaysUnsignedIsReportedAsNeedingConfirmation() async throws {
        let source = FakeKeyStateSource(current: .unverified)
        let result = try await KeyStateRules.applyRecoveryKey("test-key", to: source)
        #expect(result == .needsConfirmation)
        #expect(source.imports == 2)
        #expect(source.refreshes == 1)
        #expect(source.verificationState() == .unverified)
    }

    @Test func thePostSyncStepChecksBeforeImporting() async throws {
        let signed = FakeKeyStateSource(current: .verified)
        try await KeyStateRules.signOwnDeviceIfNeeded("test-key", source: signed)
        #expect(signed.imports == 0)

        let unsigned = FakeKeyStateSource(current: .unverified, planned: [.verified])
        try await KeyStateRules.signOwnDeviceIfNeeded("test-key", source: unsigned)
        #expect(unsigned.imports == 1)
        #expect(unsigned.verificationState() == .verified)
    }

    @Test func anImportErrorIsNotSwallowed() async {
        let source = FakeKeyStateSource(current: .unverified)
        source.failAtImport = 1
        await #expect(throws: TestKeyError.self) {
            try await KeyStateRules.applyRecoveryKey("test-key", to: source)
        }
        #expect(source.imports == 1)
    }
}

/// The wording and the field gate. The sign field needs a recovery that actually exists.
struct KeySetupStateTests {
    @Test func theSignFieldNeedsAnExistingRecovery() {
        let opened = KeySetupStatus(deviceID: "ABCDEF", identity: .verified, crossSigning: .deviceUnsigned,
                                    backup: .enabled, recovery: .enabled, backupOnServer: true)
        #expect(opened.hasRecoveryMaterial)
        #expect(opened.needsDeviceSignature)
        #expect(!opened.deviceSignatureWithoutRecovery)
        #expect(opened.needsRecoveryKeyOrSignature)

        let backupOnly = KeySetupStatus(deviceID: "ABCDEF", identity: .verified, crossSigning: .deviceUnsigned,
                                        backup: .disabled, recovery: .disabled, backupOnServer: true)
        #expect(backupOnly.needsDeviceSignature)
        #expect(!backupOnly.deviceSignatureWithoutRecovery)

        let noRecovery = KeySetupStatus(deviceID: "ABCDEF", identity: .verified, crossSigning: .deviceUnsigned,
                                        backup: .disabled, recovery: .disabled, backupOnServer: false)
        #expect(!noRecovery.hasRecoveryMaterial)
        #expect(!noRecovery.needsDeviceSignature)
        #expect(noRecovery.deviceSignatureWithoutRecovery)
        #expect(!noRecovery.needsRecoveryKeyOrSignature)
    }

    @Test func aSignedDeviceOffersNoField() {
        let signed = KeySetupStatus(deviceID: "ABCDEF", identity: .verified, crossSigning: .verified,
                                    backup: .enabled, recovery: .enabled, backupOnServer: true)
        #expect(!signed.needsDeviceSignature)
        #expect(!signed.deviceSignatureWithoutRecovery)
        #expect(!signed.needsRecoveryKeyOrSignature)
    }

    @Test func theLabelsTellTheStatesApart() {
        let labels = Set(KeyStatus.CrossSigning.allCases.map(\.label))
        #expect(labels.count == KeyStatus.CrossSigning.allCases.count)
        #expect(KeyStatus.CrossSigning.verified.label == "Eingerichtet und bestätigt")
        #expect(KeyStatus.CrossSigning.deviceUnsigned.label == "Gerät nicht signiert")
        #expect(KeyStatus.CrossSigning.deviceUnsigned.detail.contains("Self-Signing-Schlüssel"))
        #expect(!KeyStatus.CrossSigning.deviceUnsigned.detail.contains("Dein Konto ist bestätigt"))
    }

    @Test func identityTrustHasItsOwnWords() {
        #expect(KeyStatus.Identity.verified.label == "Bestätigt")
        #expect(KeyStatus.Identity.unverified.label.contains("nicht bestätigt"))
        #expect(KeyStatus.Identity.violation.label == "Hat sich geändert")
        #expect(KeyStatus.Identity.notSetUp.label == "Nicht eingerichtet")
    }
}


/// The mismatch is decided by comparing both keys, never by "still unsigned".
struct DeviceKeyComparisonTests {
    @Test func differentKeysAreAMismatch() {
        let server = ServerDeviceKey(ed25519: "SERVERKEY", signedBySelfSigning: false)
        #expect(DeviceKeyComparison.different(local: "LOKALKEY", server: server) == true)
    }

    @Test func equalKeysAreNoMismatch() {
        let server = ServerDeviceKey(ed25519: "GLEICH", signedBySelfSigning: false)
        #expect(DeviceKeyComparison.different(local: "GLEICH", server: server) == false)
    }

    @Test func anUnreadableSideIsUndecidable() {
        let server = ServerDeviceKey(ed25519: "SERVERKEY", signedBySelfSigning: true)
        #expect(DeviceKeyComparison.different(local: nil, server: server) == nil)
        #expect(DeviceKeyComparison.different(local: "LOKALKEY", server: nil) == nil)
        #expect(DeviceKeyComparison.different(local: "", server: server) == nil)
        #expect(DeviceKeyComparison.different(local: "LOKALKEY",
                                              server: ServerDeviceKey(ed25519: "", signedBySelfSigning: false)) == nil)
    }
}

/// The own confirmed devices offered for the Cockpit list: only along the chain trusted master → self-signing →
/// device. A homeserver that brings its own self-signing key offers nothing.
struct SignedDevicesTests {
    private static let user = "@labor:labor.invalid"

    private static func b64(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    private static func sign(_ body: inout [String: Any], with key: Curve25519.Signing.PrivateKey) throws {
        let message = try #require(HTTPDeviceKeysPort.canonicalJSON(body))
        let id = "ed25519:" + b64(key.publicKey.rawRepresentation)
        body["signatures"] = [user: [id: b64(try key.signature(for: Data(message.utf8)))]]
    }

    /// A server answer whose self-signing key is signed by `master` and signs IPHONE and GEFAELSCHT (the latter
    /// with a different key); FREMD carries no signature.
    private static func port(master: Curve25519.Signing.PrivateKey) throws -> HTTPDeviceKeysPort {
        let selfSigning = Curve25519.Signing.PrivateKey()
        let ssPublic = b64(selfSigning.publicKey.rawRepresentation)
        var ssObject: [String: Any] = ["user_id": user, "usage": ["self_signing"], "keys": ["ed25519:\(ssPublic)": ssPublic]]
        try sign(&ssObject, with: master)
        func device(_ id: String, signer: Curve25519.Signing.PrivateKey?) throws -> [String: Any] {
            var body: [String: Any] = ["user_id": user, "device_id": id,
                                       "algorithms": ["m.olm.v1.curve25519-aes-sha2"],
                                       "keys": ["curve25519:\(id)": "CURVE-\(id)", "ed25519:\(id)": "ED-\(id)"]]
            if let signer { try sign(&body, with: signer) }
            body["unsigned"] = ["device_display_name": "Gerät \(id)"]
            return body
        }
        let root: [String: Any] = [
            "device_keys": [user: ["IPHONE": try device("IPHONE", signer: selfSigning),
                                   "FREMD": try device("FREMD", signer: nil),
                                   "GEFAELSCHT": try device("GEFAELSCHT", signer: Curve25519.Signing.PrivateKey())]],
            "self_signing_keys": [user: ssObject],
        ]
        let data = try JSONSerialization.data(withJSONObject: root)
        return HTTPDeviceKeysPort(homeserverURL: "https://labor.invalid", accessToken: "t") { request in
            (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    @Test func onlyDevicesAlongTheTrustedChainAreListed() async throws {
        let master = Curve25519.Signing.PrivateKey()
        let devices = try await Self.port(master: master)
            .signedDevices(userID: Self.user, trustedMasterKey: Self.b64(master.publicKey.rawRepresentation))
        #expect(devices == [ServerSignedDevice(deviceID: "IPHONE", name: "Gerät IPHONE", curve25519: "CURVE-IPHONE")])
    }

    @Test func aSelfSigningKeyOfTheServerOffersNothing() async throws {
        let trusted = Curve25519.Signing.PrivateKey()
        let devices = try await Self.port(master: Curve25519.Signing.PrivateKey())
            .signedDevices(userID: Self.user, trustedMasterKey: Self.b64(trusted.publicKey.rawRepresentation))
        #expect(devices.isEmpty)
        #expect(try await Self.port(master: trusted).signedDevices(userID: Self.user, trustedMasterKey: "").isEmpty)
    }
}

/// The pinned own master key: first use pins, a change or an SDK violation refuses the offer.
struct OwnMasterPinTests {
    @Test func theFirstKeyIsPinned() {
        #expect(OwnMasterPin.decide(stored: nil, current: "M", violation: false) == .trusted(pinNow: true))
    }

    @Test func theSameKeyStaysTrusted() {
        #expect(OwnMasterPin.decide(stored: "M", current: "M", violation: false) == .trusted(pinNow: false))
    }

    @Test func aSubstitutedKeyOrAViolationIsRefused() {
        #expect(OwnMasterPin.decide(stored: "M", current: "ANDERS", violation: false) == .refused)
        #expect(OwnMasterPin.decide(stored: nil, current: "M", violation: true) == .refused)
        #expect(OwnMasterPin.decide(stored: nil, current: "", violation: false) == .refused)
    }
}

/// No change to a device without a complete backup.
struct StoreRebuildGateTests {
    @Test func withoutABackupNothingHappens() {
        #expect(StoreRebuildGate.decide(backupEnabled: false, uploadSucceeded: true) == .backupNotEnabled)
        #expect(StoreRebuildGate.decide(backupEnabled: false, uploadSucceeded: false) == .backupNotEnabled)
    }

    @Test func withoutASteadyUploadNothingHappens() {
        #expect(StoreRebuildGate.decide(backupEnabled: true, uploadSucceeded: false) == .uploadNotComplete)
    }

    @Test func aCompleteBackupAllowsTheRepair() {
        #expect(StoreRebuildGate.decide(backupEnabled: true, uploadSucceeded: true) == .allowed)
    }
}


/// The journal decides from the keychain session whether the next start rolls back or finishes the switch.
struct RepairJournalTests {
    private func session(_ device: String) -> StoredSession {
        StoredSession(homeserverURL: "https://labor.invalid", userID: "@labor:labor.invalid",
                      deviceID: device, accessToken: "token-\(device)", refreshToken: nil)
    }

    @Test func theOldSessionRollsBack() {
        let journal = RepairJournal(old: RepairJournal.Device(session("ALT")),
                                    new: RepairJournal.Device(session("NEU")), phase: .switching)
        #expect(RepairRecovery.step(journal: journal, stored: session("ALT")) == .rollback)
    }

    @Test func theNewSessionCompletesTheSwitch() {
        let journal = RepairJournal(old: RepairJournal.Device(session("ALT")),
                                    new: RepairJournal.Device(session("NEU")), phase: .adopting)
        #expect(RepairRecovery.step(journal: journal, stored: session("NEU")) == .complete)
    }

    @Test func anyOtherSessionIsRefused() {
        let journal = RepairJournal(old: RepairJournal.Device(session("ALT")),
                                    new: RepairJournal.Device(session("NEU")), phase: .switching)
        #expect(RepairRecovery.step(journal: journal, stored: session("FREMD")) == .refuse)
        let withoutNew = RepairJournal(old: RepairJournal.Device(session("ALT")), new: nil, phase: .switching)
        #expect(RepairRecovery.step(journal: withoutNew, stored: session("ALT")) == .rollback)
        #expect(RepairRecovery.step(journal: withoutNew, stored: session("FREMD")) == .refuse)
    }
}


/// A soft logout means the device still exists: only a refresh can end it. A hard 401 means it is gone.
struct LogoutRuleTests {
    @Test func aSuccessfulLogoutIsDone() {
        #expect(LogoutRule.answer(status: 200, body: "{}") == .loggedOut)
    }

    @Test func aHardUnknownTokenIsAlreadyGone() {
        #expect(LogoutRule.answer(status: 401, body: #"{"errcode":"M_UNKNOWN_TOKEN"}"#) == .loggedOut)
    }

    @Test func aSoftLogoutIsNotGone() {
        let body = #"{"errcode":"M_UNKNOWN_TOKEN","soft_logout":true}"#
        #expect(LogoutRule.answer(status: 401, body: body) == .softLoggedOut)
        let spaced = #"{"errcode":"M_UNKNOWN_TOKEN","soft_logout": true}"#
        #expect(LogoutRule.answer(status: 401, body: spaced) == .softLoggedOut)
    }

    @Test func anyOtherAnswerIsAFailure() {
        #expect(LogoutRule.answer(status: 500, body: "") == .failed)
        #expect(LogoutRule.answer(status: 429, body: "{}") == .failed)
        // A proxy or gateway answered 401 without the Matrix error: that proves nothing about the device.
        #expect(LogoutRule.answer(status: 401, body: "<html>proxy</html>") == .failed)
        #expect(LogoutRule.answer(status: 401, body: #"{"errcode":"M_FORBIDDEN"}"#) == .failed)
    }

    @Test func aForbiddenUnknownTokenIsGone() {
        #expect(LogoutRule.answer(status: 403, body: #"{"errcode":"M_UNKNOWN_TOKEN"}"#) == .loggedOut)
    }

    @Test func aSoftFlagThatIsFalseIsGone() {
        #expect(LogoutRule.answer(status: 401,
                                  body: #"{"errcode":"M_UNKNOWN_TOKEN","soft_logout":false}"#) == .loggedOut)
    }
}


/// The crash restore must never delete a real -wal or -shm: a staging folder only fills missing names, a complete
/// kept set replaces all three.
struct StoreRestoreTests {
    @MainActor
    private func makeInbox(_ directory: URL) -> InboxModel {
        InboxModel(store: MemorySessionStore(), dataDirectory: directory,
                   defaults: Testsuite.defaults("restore-test"),
                   extensionSession: SharedExtensionSession(keychain: MemoryExtensionKeychain()),
                   signOutCleanup: SignOutCleanup(removeDonations: {}, removeNotifications: {},
                                                  removeTemporaryMedia: {}),
                   repairTokens: MemoryRepairTokenStore())
    }

    private func data(_ directory: URL) throws -> URL {
        let data = directory.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        return data
    }

    @Test @MainActor func aStagingFolderOnlyFillsMissingNames() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("restore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try data(directory)
        try Data("wal".utf8).write(to: data.appendingPathComponent("matrix-sdk-crypto.sqlite3-wal"))
        try Data("shm".utf8).write(to: data.appendingPathComponent("matrix-sdk-crypto.sqlite3-shm"))
        let staging = data.appendingPathComponent("neuaufbau-1.tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data("db".utf8).write(to: staging.appendingPathComponent("matrix-sdk-crypto.sqlite3"))

        makeInbox(directory).restoreRenamedFromDisk()

        #expect(FileManager.default.fileExists(atPath: data.appendingPathComponent("matrix-sdk-crypto.sqlite3").path))
        #expect(try String(contentsOf: data.appendingPathComponent("matrix-sdk-crypto.sqlite3-wal"), encoding: .utf8) == "wal")
        #expect(try String(contentsOf: data.appendingPathComponent("matrix-sdk-crypto.sqlite3-shm"), encoding: .utf8) == "shm")
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    @Test @MainActor func aCompleteKeptSetReplacesTheOriginals() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("restore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try data(directory)
        // A new client already wrote its own files at the original names.
        try Data("neu".utf8).write(to: data.appendingPathComponent("matrix-sdk-crypto.sqlite3"))
        try Data("neuwal".utf8).write(to: data.appendingPathComponent("matrix-sdk-crypto.sqlite3-wal"))
        let kept = data.appendingPathComponent("crypto-store.vor-neuaufbau-7", isDirectory: true)
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        try Data("alt".utf8).write(to: kept.appendingPathComponent("matrix-sdk-crypto.sqlite3"))
        try Data("altwal".utf8).write(to: kept.appendingPathComponent("matrix-sdk-crypto.sqlite3-wal"))
        try Data("altshm".utf8).write(to: kept.appendingPathComponent("matrix-sdk-crypto.sqlite3-shm"))

        makeInbox(directory).restoreRenamedFromDisk()

        #expect(try String(contentsOf: data.appendingPathComponent("matrix-sdk-crypto.sqlite3"), encoding: .utf8) == "alt")
        #expect(try String(contentsOf: data.appendingPathComponent("matrix-sdk-crypto.sqlite3-wal"), encoding: .utf8) == "altwal")
        #expect(try String(contentsOf: data.appendingPathComponent("matrix-sdk-crypto.sqlite3-shm"), encoding: .utf8) == "altshm")
        #expect(!FileManager.default.fileExists(atPath: kept.path))
    }
}


/// The central choice must keep labs, tests and scripts away from the user's keychain.
struct RepairTokenChoiceTests {
    @Test func testsNeverGetTheSystemKeychain() {
        #expect(SchluesselSpeicher.auswahl == .arbeitsspeicher)
    }

    @Test func theRepairTokenStoreRoundTripsInMemory() throws {
        let store = SchluesselSpeicher.reparaturToken()
        try store.save(RepairTokens(access: "a", refresh: "r"), deviceID: "GERAET")
        #expect(store.tokens(deviceID: "GERAET") == RepairTokens(access: "a", refresh: "r"))
        store.remove(deviceID: "GERAET")
        #expect(store.tokens(deviceID: "GERAET") == nil)
    }
}


/// The repair tokens must use the keychain kind that works on the Mac (no provisioning profile), and never the
/// data-protection keychain there.
struct ReparaturSchluesselbundTests {
    @Test func theRepairKeychainIsTheFileBasedKindOnMacOS() {
        #expect(SchluesselSpeicher.reparaturTokenDataProtection == false)
    }
}
