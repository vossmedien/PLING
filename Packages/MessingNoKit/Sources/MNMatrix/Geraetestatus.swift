import Foundation
import MatrixRustSDK

/// The account's own identity as far as this device knows it. Only two booleans, no key material and no content.
struct OwnIdentityState: Equatable, Sendable {
    var isVerified: Bool
    var hasViolation: Bool
}

/// The crypto facts the key page needs, behind a protocol so the state rule and the import steps can be tested
/// without a homeserver. Production uses `SDKKeyStateSource`; tests use a scripted double.
protocol KeyStateSource: Sendable {
    /// The SDK's verdict for **this device**: signed by the account's self-signing key or not.
    func verificationState() -> VerificationState
    /// `nil` means the store definitely holds no identity; throwing means the read failed and proves nothing.
    func ownIdentity() async throws -> OwnIdentityState?
    /// The user's recovery key import. The key is not stored here.
    func importRecovery(recoveryKey: String) async throws
    func waitForInitialization() async
    /// Asks the server for the own user's current device keys once, so a stale own-device entry cannot decide the
    /// import. Nothing is signed here.
    func refreshOwnDevice() async
}

/// The two honest outcomes of one recovery import. `needsConfirmation` means the key opened, but this device could
/// not be signed with it alone: the local device keys differ from the server's copy, and only a rebuilt store can
/// upload keys the server accepts.
enum RecoveryApplyResult: Equatable, Sendable {
    case signed
    case needsConfirmation
}

/// Adapter for matrix-rust-components-swift 26.10.27. `fallbackToServer` is true only at the login gate, where the
/// sync has not filled the store yet; that is one keys query, no room and no content.
struct SDKKeyStateSource: KeyStateSource {
    let encryption: Encryption
    let userID: String
    let fallbackToServer: Bool

    func verificationState() -> VerificationState { encryption.verificationState() }

    func ownIdentity() async throws -> OwnIdentityState? {
        guard let identity = try await encryption.userIdentity(userId: userID,
                                                               fallbackToServer: fallbackToServer) else {
            return nil
        }
        return OwnIdentityState(isVerified: identity.isVerified(),
                                hasViolation: identity.hasVerificationViolation())
    }

    func importRecovery(recoveryKey: String) async throws {
        try await encryption.recover(recoveryKey: recoveryKey)
    }

    func waitForInitialization() async {
        await encryption.waitForE2eeInitializationTasks()
    }

    func refreshOwnDevice() async {
        // The identity read with `fallbackToServer` is the documented way to let the store see the server's current
        // keys for the own user. A failure changes nothing: the import below still runs.
        _ = try? await encryption.userIdentity(userId: userID, fallbackToServer: true)
        await encryption.waitForE2eeInitializationTasks()
    }
}

/// The two answers the page shows, computed from one read of the same source.
struct KeySnapshot: Equatable, Sendable {
    var lookup: KeyStatus.IdentityLookup
    var identity: KeyStatus.Identity
    var crossSigning: KeyStatus.CrossSigning
}

/// The single place for the device-status rule and the two import steps. Pure except for the injected source.
enum KeyStateRules {
    /// One identity read and one device read. A failed identity read stays `unknown`; it never turns into
    /// "not set up". A device that the SDK reports as signed is `verified` even when the identity read failed.
    static func snapshot(_ source: KeyStateSource) async -> KeySnapshot {
        let lookup: KeyStatus.IdentityLookup
        var found: OwnIdentityState?
        do {
            found = try await source.ownIdentity()
            lookup = found == nil ? .none : .found
        } catch {
            found = nil
            lookup = .failed
        }
        return KeySnapshot(lookup: lookup,
                           identity: identity(lookup: lookup, found),
                           crossSigning: crossSigning(lookup: lookup, device: source.verificationState()))
    }

    /// The local store may simply not be filled yet, so a local `nil` is not proof that the account has no identity.
    /// Ask the server once in that case; only its empty answer is `not set up`. A failed server read stays `unknown`.
    /// A filled local store never causes the extra query.
    static func load(local: KeyStateSource, server: KeyStateSource) async -> KeySnapshot {
        let first = await snapshot(local)
        guard first.lookup == .none else { return first }
        return await snapshot(server)
    }

    static func crossSigning(lookup: KeyStatus.IdentityLookup,
                             device: VerificationState) -> KeyStatus.CrossSigning {
        // The device verdict stands on its own: a failed or missing identity read cannot take a signature away.
        if device == .verified { return .verified }
        switch lookup {
        case .failed:
            return .unknown
        case .none:
            return .notSetUp
        case .found:
            switch device {
            case .verified: return .verified
            case .unverified: return .deviceUnsigned
            case .unknown: return .unknown
            }
        }
    }

    static func identity(lookup: KeyStatus.IdentityLookup,
                         _ found: OwnIdentityState?) -> KeyStatus.Identity {
        switch lookup {
        case .failed:
            return .unknown
        case .none:
            return .notSetUp
        case .found:
            guard let found else { return .unknown }
            if found.hasViolation { return .violation }
            return found.isVerified ? .verified : .unverified
        }
    }

    /// Opens the recovery. The SDK signs this device during the import when it already knows it; a login gate
    /// imports before the first sync, so the same import is repeated once after initialization. With the same key
    /// this is idempotent and creates no second signature. The key is not stored or logged.
    ///
    /// The retry is not a blind repeat: it asks the server for the own user's current device keys first. When the
    /// store held a different copy of this device, only that read can bring the server's view into the store.
    static func applyRecoveryKey(_ key: String, to source: KeyStateSource) async throws -> RecoveryApplyResult {
        try await source.importRecovery(recoveryKey: key)
        await source.waitForInitialization()
        if source.verificationState() == .verified { return .signed }
        await source.refreshOwnDevice()
        try await source.importRecovery(recoveryKey: key)
        await source.waitForInitialization()
        return source.verificationState() == .verified ? .signed : .needsConfirmation
    }

    /// The post-sync half of the gate: only import again when the device still has no signature. Checking first
    /// keeps an already signed device from uploading anything.
    static func signOwnDeviceIfNeeded(_ key: String, source: KeyStateSource) async throws {
        guard source.verificationState() != .verified else { return }
        try await source.importRecovery(recoveryKey: key)
        await source.waitForInitialization()
    }
}
