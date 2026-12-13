import Foundation
import MatrixRustSDK
import Security
import MNAccess
import MNCockpit

/// The keychain accounts of the service (ARCHITEKTUR §1.2 "Zugangsdaten"). All of them live under one keychain
/// service, `org.example.pling.source.cockpit`; none is ever written to a file, an argument, a log or the room.
public enum CockpitServiceSecret {
    public static let keychainService = "org.example.pling.source.cockpit"
    public static let session = "dienst.sitzung"
    public static let storePassphrase = "dienst.speicher"
    public static let recoveryKey = "dienst.wiederherstellung"
    public static let controlToken = "cockpit.steuertoken"
    /// Set once step 3 of P3 is done: a resumed setup must not send the (now worthless) start password again.
    public static let passwordReplaced = "dienst.passwort-ersetzt"
}

/// The Matrix session of the service account, as the keychain holds it.
public struct CockpitServiceSession: Codable, Equatable, Sendable {
    public var homeserver: String
    public var userID: String
    public var deviceID: String
    public var accessToken: String
    public var refreshToken: String?

    public init(homeserver: String, userID: String, deviceID: String, accessToken: String, refreshToken: String?) {
        self.homeserver = homeserver
        self.userID = userID
        self.deviceID = deviceID
        self.accessToken = accessToken
        self.refreshToken = refreshToken
    }
}

public enum CockpitAccountError: Error, LocalizedError, Equatable {
    case notSignedIn
    case setupIncomplete(String)
    case passwordChange(String)
    case secretStorage
    case storeKeyUnreadable

    public var errorDescription: String? {
        switch self {
        case .storeKeyUnreadable:
            "Der Schlüssel des Dienstspeichers ist im Schlüsselbund gerade nicht lesbar; der Speicher bleibt unverändert. "
                + "Fehlt er dauerhaft, den Dienst abmelden und neu einrichten."
        case .notSignedIn: "Das Dienstkonto ist nicht angemeldet."
        case .setupIncomplete(let detail): "Einrichtung unvollständig: \(detail)"
        case .passwordChange(let detail): "Passwortwechsel fehlgeschlagen: \(detail)"
        case .secretStorage: "Schlüsselbund nicht beschreibbar."
        }
    }
}

/// The service's own Matrix account (ARCHITEKTUR §1.2, §1.3 Nr. 4). It builds the hardened client, signs in once
/// with the start password, sets up cross-signing and recovery, then replaces the password with a random one it
/// never stores. Afterwards only the session exists.
public struct CockpitServiceAccount: Sendable {
    /// The SDK store of the service, encrypted with a random passphrase from the keychain.
    public let storeDirectory: URL
    public let secrets: any SecretStorage

    public init(storeDirectory: URL, secrets: any SecretStorage) {
        self.storeDirectory = storeDirectory
        self.secrets = secrets
    }

    public var hasSession: Bool { session() != nil }

    public func session() -> CockpitServiceSession? {
        secrets.read(CockpitServiceSecret.session)
            .flatMap { try? JSONDecoder().decode(CockpitServiceSession.self, from: $0) }
    }

    /// The hardened builder.
    ///
    /// - `coupled == false` (before and during the SAS coupling): room keys go to devices signed by their owner
    ///   (`identityBasedStrategy`). With `onlyTrustedDevices` the service could not encrypt a single verification
    ///   event for the user, whose identity it trusts only after the SAS: the coupling would deadlock.
    /// - `coupled == true`: `onlyTrustedDevices` as §1.3 Nr. 4 requires; a device the server slips in gets no key.
    ///
    /// In both cases the service decrypts only events from cross-signed devices.
    func builder(homeserver: String, coupled: Bool, restoring: Bool = false) throws -> ClientBuilder {
        let data = storeDirectory.appendingPathComponent("data", isDirectory: true)
        let cache = storeDirectory.appendingPathComponent("cache", isDirectory: true)
        for directory in [storeDirectory, data, cache] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        return ClientBuilder()
            .homeserverUrl(url: homeserver)
            .sqliteStore(config: SqliteStoreBuilder(dataPath: data.path, cachePath: cache.path)
                .passphrase(passphrase: try storePassphrase(storeExists: restoring || Self.hasFiles(data))))
            .slidingSyncVersionBuilder(versionBuilder: .native)
            .autoEnableCrossSigning(autoEnableCrossSigning: true)
            .roomKeyRecipientStrategy(strategy: coupled ? .onlyTrustedDevices : .identityBasedStrategy)
            .decryptionSettings(decryptionSettings: DecryptionSettings(senderDeviceTrustRequirement: .crossSigned))
    }

    /// A new passphrase only for a new store. With a store on disk an unreadable passphrase (a keychain read that fails
    /// for a moment, e.g. securityd's `CSSMERR_DL_DATABASE_CORRUPT` at the service's start, product 10.11.) must not
    /// be replaced: the new one would lock the store, its device keys and room keys for good. The start fails instead
    /// and the next start reads the old passphrase again.
    func storePassphrase(storeExists: Bool) throws -> String {
        if let existing = secrets.read(CockpitServiceSecret.storePassphrase),
           let text = String(data: existing, encoding: .utf8) { return text }
        guard !storeExists else { throw CockpitAccountError.storeKeyUnreadable }
        let passphrase = try Self.random(32)
        do { try secrets.write(Data(passphrase.utf8), account: CockpitServiceSecret.storePassphrase) } catch {
            throw CockpitAccountError.secretStorage
        }
        return passphrase
    }

    static func hasFiles(_ directory: URL) -> Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).isEmpty == false
    }

    /// Step 1 of P3: the login with the start password. The session goes into the keychain right away, so a crash
    /// in step 2 restarts with it instead of needing a new start password.
    public func signIn(homeserver: String, user: String, password: String) async throws -> Client {
        let client = try await builder(homeserver: homeserver, coupled: false).build()
        try await client.login(username: user, password: password, initialDeviceName: "Pling Cockpit-Dienst",
                               deviceId: nil)
        try save(client.session(), homeserver: homeserver)
        return client
    }

    /// Restores the stored session. Nil without one.
    public func restore(coupled: Bool) async throws -> Client? {
        guard let stored = session() else { return nil }
        let client = try await builder(homeserver: stored.homeserver, coupled: coupled, restoring: true).build()
        try await client.restoreSession(session: Session(
            accessToken: stored.accessToken, refreshToken: stored.refreshToken, userId: stored.userID,
            deviceId: stored.deviceID, homeserverUrl: stored.homeserver, oauthData: nil, slidingSyncVersion: .native))
        return client
    }

    private func save(_ session: Session, homeserver: String) throws {
        let stored = CockpitServiceSession(homeserver: homeserver, userID: session.userId, deviceID: session.deviceId,
                                           accessToken: session.accessToken, refreshToken: session.refreshToken)
        do { try secrets.write(try JSONEncoder().encode(stored), account: CockpitServiceSecret.session) } catch {
            throw CockpitAccountError.secretStorage
        }
    }

    /// Step 2 of P3, with a running sync: the cross-signing identity (created by `autoEnableCrossSigning`, else
    /// reset with the start password when the server asks for a UIA) and the recovery, whose key goes into the
    /// keychain only. Throws `setupIncomplete` and leaves the password alone when anything is missing.
    public func secureIdentity(_ client: Client, password: String) async throws {
        let encryption = client.encryption()
        await encryption.waitForE2eeInitializationTasks()
        // The state is `unknown` until the first sync has fetched the own identity. Ceiling: 15 s polling, once.
        for _ in 0..<150 where encryption.verificationState() == .unknown {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if encryption.verificationState() != .verified,
           let key = secrets.read(CockpitServiceSecret.recoveryKey).flatMap({ String(data: $0, encoding: .utf8) }) {
            // Store lost, keychain kept: the identity stays, the new device signs itself from the recovery (§1.2).
            try await encryption.recover(recoveryKey: key)
        }
        if encryption.verificationState() != .verified {
            guard let handle = try await encryption.resetIdentity() else {
                throw CockpitAccountError.setupIncomplete("keine Cross-Signing-Identität")
            }
            switch handle.authType() {
            case .uiaa(let info):
                try await handle.reset(auth: .password(passwordDetails: AuthDataPasswordDetails(
                    identifier: try client.userId(), password: password, session: info.session)))
            case .oAuth:
                await handle.cancel()
                throw CockpitAccountError.setupIncomplete("OAuth wird nicht unterstützt")
            }
        }
        if secrets.read(CockpitServiceSecret.recoveryKey) == nil {
            let key = try await encryption.enableRecovery(waitForBackupsToUpload: false, key: nil,
                                                          progressListener: RecoveryProgressSink())
            do { try secrets.write(Data(key.utf8), account: CockpitServiceSecret.recoveryKey) } catch {
                throw CockpitAccountError.secretStorage
            }
        }
        guard encryption.verificationState() == .verified else {
            throw CockpitAccountError.setupIncomplete("Gerät nicht über Cross-Signing bestätigt")
        }
    }

    /// Step 3 of P3: a new random password over `POST /account/password` with a UIA (the bindings have no call for
    /// it). The new password is never stored; afterwards the start password is worthless and only the session
    /// remains. Recovery needs a new start password from the server admin (§1.2).
    public func replacePassword(_ client: Client, startPassword: String,
                                session: URLSession = .shared) async throws {
        guard let stored = self.session() else { throw CockpitAccountError.notSignedIn }
        guard let url = URL(string: stored.homeserver)?.appendingPathComponent("_matrix/client/v3/account/password")
        else { throw CockpitAccountError.passwordChange("Serveradresse") }
        let newPassword = try Self.random(32)
        var body: [String: Any] = ["new_password": newPassword, "logout_devices": false]
        func post() async throws -> (Int, [String: Any]) {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("Bearer \(stored.accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return (status, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
        }
        var (status, answer) = try await post()
        if status == 401 {
            body["auth"] = [
                "type": "m.login.password",
                "identifier": ["type": "m.id.user", "user": stored.userID],
                "password": startPassword,
                "session": answer["session"] as? String ?? "",
            ] as [String: Any]
            (status, answer) = try await post()
        }
        guard status == 200 else {
            throw CockpitAccountError.passwordChange("HTTP \(status) \(answer["errcode"] as? String ?? "")")
        }
        do { try secrets.write(Data("1".utf8), account: CockpitServiceSecret.passwordReplaced) } catch {
            throw CockpitAccountError.secretStorage
        }
    }

    public var passwordReplaced: Bool { secrets.read(CockpitServiceSecret.passwordReplaced) != nil }

    /// Logs the device out (best effort) and removes session, recovery key, store passphrase and SDK store.
    /// The server gets 15 s: the sign-out of the main account waits for this one, and nothing local depends on it.
    /// The SDK's logout ignores cancellation, so a task group would wait for it all the same; it runs on unstructured
    /// and this call returns at the limit (review 20.11.).
    public func wipe(_ client: Client?) async {
        if let client {
            let (ende, fertig) = AsyncStream<Void>.makeStream()
            Task {
                try? await client.logout()
                fertig.finish()
            }
            let uhr = Task {
                try? await Task.sleep(for: .seconds(15))
                fertig.finish()
            }
            for await _ in ende {}
            uhr.cancel()
        }
        for account in [CockpitServiceSecret.session, CockpitServiceSecret.recoveryKey,
                        CockpitServiceSecret.storePassphrase, CockpitServiceSecret.controlToken,
                        CockpitServiceSecret.passwordReplaced] {
            secrets.delete(account)
        }
        try? FileManager.default.removeItem(at: storeDirectory)
    }

    static func random(_ count: Int) throws -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            throw CockpitAccountError.secretStorage
        }
        return Data(bytes).base64EncodedString()
    }
}

/// `enableRecovery` reports progress; the service only needs the result.
final class RecoveryProgressSink: EnableRecoveryProgressListener, @unchecked Sendable {
    func onUpdate(status: EnableRecoveryProgress) {}
}
