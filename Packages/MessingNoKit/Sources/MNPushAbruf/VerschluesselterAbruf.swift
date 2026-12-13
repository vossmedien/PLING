import Foundation
import MatrixRustSDK

/// What the SDK's notification client returns for one push: the event as JSON (decrypted when the key was there)
/// and the names the room's state gives. The caller reads the JSON with the same rule as an unencrypted event.
public struct PushInhalt: Sendable, Equatable {
    public let rawEvent: String
    public let absenderName: String?
    public let absenderAvatar: String?
    public let raumName: String?
}

/// Opens this device's crypto store from the notification extension and asks the SDK's notification client for one
/// event. The extension runs beside the app, so both sides hold the SDK's cross-process lock under their own name.
///
/// One fetch at a time per extension process (`reihe`), and each client holds the lock under a name of its own: a
/// burst of pushes or a fetch that outlived its push never puts two OlmMachines on the store, and every change of
/// holder raises the lock's generation, so a client reloads what another one wrote. At most one client is alive.
///
/// The extension never renews the access token: without a refresh token the SDK cannot rotate it, and a rotation
/// here would leave the app with a dead token. An expired token simply ends in nil, the caller keeps its fallback.
public enum VerschluesselterAbruf {
    public struct Zugang: Sendable {
        public let homeserver: String
        public let accessToken: String
        public let userID: String
        public let deviceID: String

        public init(homeserver: String, accessToken: String, userID: String, deviceID: String) {
            self.homeserver = homeserver
            self.accessToken = accessToken
            self.userID = userID
            self.deviceID = deviceID
        }
    }

    /// The app's holder name for the same lock; both must differ, or one process would take the other's lease.
    public static let appHalter = "main"
    /// A holder of its own for every extension client. The SQLite lease hands the same holder the lock again without
    /// raising the generation, so two clients under one name would both hold it and never reload each other's writes.
    static func erweiterungHalter() -> String { "nse-\(UUID().uuidString)" }

    /// Every fetch of this process, one after the other.
    public static let reihe = Reihe()

    /// The SDK's own limits stay below the caller's deadline, so a fetch usually ends by itself before it is left
    /// behind: 3 + 3 + 5 s for the room's sync and the decryption.
    static let zeitlimits = NotificationClientTimeouts(syncPollTimeout: 3, syncNetworkTimeout: 3, decryptionDeadline: 5,
                                                       encryptionSyncPollTimeout: 2, encryptionSyncNetworkTimeout: 3)

    /// The decrypted event within `frist`, else nil; the push then shows what it can without the text. The fetch
    /// queues behind any still running one, and the deadline counts the waiting too. A fetch past its deadline runs
    /// on alone in the queue (the SDK call cannot be cancelled) and is the only one on the store until it ends.
    /// `melde` gets the reason in words without ids or content, for the caller's log.
    public static func abrufen(_ zugang: Zugang, ablage: URL, cache: URL, roomID: String, eventID: String,
                               frist: Duration, melde: (@Sendable (String) -> Void)? = nil) async -> PushInhalt? {
        // The deadline counts from the push, the wait in the queue included; a job still queued at its end is skipped.
        let job = await reihe.anstellen(bis: ContinuousClock.now + frist) {
            await einzeln(zugang, ablage: ablage, cache: cache, roomID: roomID, eventID: eventID, melde: melde)
        }
        return await mitFrist(frist, job)
    }

    /// One fetch with a client of its own, which ends with it. Only `reihe` calls this.
    static func einzeln(_ zugang: Zugang, ablage: URL, cache: URL, roomID: String, eventID: String,
                        melde: (@Sendable (String) -> Void)?) async -> PushInhalt? {
        guard PushAblage.gehoert(ablage, userID: zugang.userID, deviceID: zugang.deviceID) else {
            melde?(PushErgebnisWort.Grund.speicher)
            return nil
        }
        do {
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            let session = Session(accessToken: zugang.accessToken, refreshToken: nil, userId: zugang.userID,
                                  deviceId: zugang.deviceID, homeserverUrl: zugang.homeserver, oauthData: nil,
                                  slidingSyncVersion: .native)
            let client = try await ClientBuilder()
                .sessionPaths(dataPath: ablage.appendingPathComponent("data").path, cachePath: cache.path)
                .homeserverUrl(url: zugang.homeserver)
                .slidingSyncVersionBuilder(versionBuilder: .native)
                .crossProcessLockConfig(crossProcessLockConfig: .multiProcess(holderName: erweiterungHalter()))
                // The SDK requires a session delegate with the multi-process lock.
                .setSessionDelegate(sessionDelegate: NurLesen(session: session))
                .systemIsMemoryConstrained()
                .build()
            try await client.restoreSessionWith(session: session, roomLoadSettings: .one(roomId: roomID))
            let benachrichtigung = try await client.notificationClientWithTimeouts(processSetup: .multipleProcesses,
                                                                                   timeouts: zeitlimits)
            guard case .event(let item) = try await benachrichtigung.getNotification(roomId: roomID, eventId: eventID) else {
                melde?(PushErgebnisWort.Grund.keinEreignis)
                return nil
            }
            return PushInhalt(rawEvent: item.rawEvent, absenderName: item.senderInfo.displayName,
                              absenderAvatar: item.senderInfo.avatarUrl, raumName: item.roomInfo.displayName)
        } catch {
            melde?("\(PushErgebnisWort.Grund.sdkPraefix) \(type(of: error)): \(String(describing: error).prefix(160))")
            return nil
        }
    }
}

/// Hands the SDK the extension's session and keeps nothing it reports back: the extension holds no refresh token, so
/// the SDK has nothing to renew, and the app stays the only writer of the stored session.
private final class NurLesen: ClientSessionDelegate, @unchecked Sendable {
    private let session: Session
    init(session: Session) { self.session = session }

    func retrieveSessionFromKeychain(userId: String) throws -> Session {
        guard userId == session.userId else { throw FremdeSitzung() }
        return session
    }

    func saveSessionInKeychain(session: Session) {}

    private struct FremdeSitzung: Error {}
}
