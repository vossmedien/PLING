import CryptoKit
import Foundation
import OSLog

/// The server's published copy of one device: only the public ed25519 key and whether the account's self-signing
/// key signed it. No private key, no message, no room.
public struct ServerDeviceKey: Equatable, Sendable {
    public var ed25519: String
    public var signedBySelfSigning: Bool

    public init(ed25519: String, signedBySelfSigning: Bool) {
        self.ed25519 = ed25519
        self.signedBySelfSigning = signedBySelfSigning
    }
}

/// One device of the own account that the account's self-signing key signed. Public material only.
public struct ServerSignedDevice: Equatable, Sendable {
    public var deviceID: String
    public var name: String?
    public var curve25519: String
}

/// Reads the server's device keys for the own account. A transport is injected, so tests never need a server.
public protocol ServerDeviceKeysPort: Sendable {
    func deviceKey(userID: String, deviceID: String) async throws -> ServerDeviceKey?
}

/// `POST /_matrix/client/v3/keys/query` with the session token. The response is public key material only.
public struct HTTPDeviceKeysPort: ServerDeviceKeysPort {
    public let homeserverURL: String
    public let accessToken: String
    public let transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public init(homeserverURL: String, accessToken: String,
                transport: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
                    try await URLSession.shared.data(for: $0)
                }) {
        self.homeserverURL = homeserverURL
        self.accessToken = accessToken
        self.transport = transport
    }

    public func deviceKey(userID: String, deviceID: String) async throws -> ServerDeviceKey? {
        let root = try await query(userID: userID)
        guard let device = ((root["device_keys"] as? [String: Any])?[userID] as? [String: Any])?[deviceID]
                as? [String: Any],
              let keys = device["keys"] as? [String: String],
              let ownKey = keys["ed25519:\(deviceID)"] ?? keys.first(where: { $0.key.hasPrefix("ed25519:") })?.value
        else { return nil }
        return ServerDeviceKey(ed25519: ownKey, signedBySelfSigning: Self.signedBySelfSigning(device, root: root,
                                                                                               userID: userID))
    }

    /// Every device of the account that the user confirmed: signed by the self-signing key, which itself must carry
    /// a valid signature by `trustedMasterKey`, the master key of the identity this device verified locally. The
    /// server's copy alone never decides, so a homeserver cannot slip in a key of its own. Public keys and the display
    /// name only; the name is unsigned and only a label, the device ID is shown next to it.
    public func signedDevices(userID: String, trustedMasterKey: String) async throws -> [ServerSignedDevice] {
        let root = try await query(userID: userID)
        let chain = Self.selfSigningSignedByMaster(root: root, userID: userID, masterKey: trustedMasterKey)
        let all = (root["device_keys"] as? [String: Any])?[userID] as? [String: Any]
        let kurz = (all ?? [:]).map { id, value in
            let signiert = (value as? [String: Any]).map { Self.signedBySelfSigning($0, root: root, userID: userID) } ?? false
            return "\(id.prefix(4)):\(signiert ? "s" : "u")"
        }.sorted().joined(separator: ",")
        Logger(subsystem: "org.example.pling.source", category: "cockpit").info(
            "geraeteangebot: Server \(kurz, privacy: .public), Kette \(chain, privacy: .public)")
        guard chain, let devices = all else { return [] }
        return devices.compactMap { id, value in
            guard let device = value as? [String: Any], let keys = device["keys"] as? [String: String],
                  let curve = keys["curve25519:\(id)"],
                  Self.signedBySelfSigning(device, root: root, userID: userID) else { return nil }
            let name = (device["unsigned"] as? [String: Any])?["device_display_name"] as? String
            return ServerSignedDevice(deviceID: id, name: name, curve25519: curve)
        }.sorted { $0.deviceID < $1.deviceID }
    }

    private func query(userID: String) async throws -> [String: Any] {
        guard let url = URL(string: homeserverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            + "/_matrix/client/v3/keys/query") else {
            throw ServerKeyFehler.adresse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["device_keys": [userID: []]])
        let (data, response) = try await transport(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw ServerKeyFehler.antwort(status)
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    /// The published self-signing key carries a valid signature by the given (locally trusted) master key.
    static func selfSigningSignedByMaster(root: [String: Any], userID: String, masterKey: String) -> Bool {
        guard !masterKey.isEmpty,
              let selfSigning = (root["self_signing_keys"] as? [String: Any])?[userID] as? [String: Any] else {
            return false
        }
        return signed(selfSigning, userID: userID, by: ["ed25519:\(masterKey)": masterKey])
    }

    /// A signature by the account's self-signing key, verified against the published public key.
    static func signedBySelfSigning(_ device: [String: Any], root: [String: Any], userID: String) -> Bool {
        guard let selfSigning = (root["self_signing_keys"] as? [String: Any])?[userID] as? [String: Any],
              let signingKeys = selfSigning["keys"] as? [String: String] else { return false }
        return signed(device, userID: userID, by: signingKeys)
    }

    /// One valid signature of `userID` over the canonical object by one of `signingKeys` (key ID → base64 key).
    static func signed(_ object: [String: Any], userID: String, by signingKeys: [String: String]) -> Bool {
        guard let signatures = (object["signatures"] as? [String: Any])?[userID] as? [String: String],
              let message = canonicalJSON(object.filter { $0.key != "signatures" && $0.key != "unsigned" })
        else { return false }
        for (keyID, signature) in signatures {
            guard let publicKey = signingKeys[keyID],
                  let keyData = base64(publicKey), let signatureData = base64(signature),
                  let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
            else { continue }
            if key.isValidSignature(signatureData, for: Data(message.utf8)) { return true }
        }
        return false
    }

    /// Canonical JSON as the Matrix spec defines it: sorted keys, no whitespace, no escaped slashes.
    static func canonicalJSON(_ value: Any) -> String? {
        if let object = value as? [String: Any] {
            let parts = object.keys.sorted().compactMap { key -> String? in
                guard let inner = canonicalJSON(object[key] as Any) else { return nil }
                return canonicalString(key) + ":" + inner
            }
            guard parts.count == object.count else { return nil }
            return "{" + parts.joined(separator: ",") + "}"
        }
        if let array = value as? [Any] {
            let parts = array.compactMap { canonicalJSON($0) }
            guard parts.count == array.count else { return nil }
            return "[" + parts.joined(separator: ",") + "]"
        }
        if let text = value as? String { return canonicalString(text) }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func canonicalString(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\u{0A}": out += "\\n"
            case "\u{0D}": out += "\\r"
            case "\u{09}": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    static func base64(_ text: String) -> Data? {
        var padded = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        padded += String(repeating: "=", count: (4 - padded.count % 4) % 4)
        return Data(base64Encoded: padded)
    }
}

/// The own master key Pling trusts for the Cockpit device offer. The SDK's "device verified" alone does not prove
/// the master key is genuine (a homeserver could publish a substitute identity and sign this device with it), so the
/// first key seen while this device is verified is pinned locally and every later read must match it.
/// Ceiling: trust on first use; the stricter path is the service checking the pins against the owner identity it
/// verified by emojis (SAS).
public enum OwnMasterPin {
    public enum Decision: Equatable, Sendable {
        case trusted(pinNow: Bool)
        case refused
    }

    public static func decide(stored: String?, current: String, violation: Bool) -> Decision {
        guard !violation, !current.isEmpty else { return .refused }
        guard let stored else { return .trusted(pinNow: true) }
        return stored == current ? .trusted(pinNow: false) : .refused
    }
}

public enum ServerKeyFehler: Error, Equatable {
    case adresse
    case antwort(Int)
}

/// The one rule for "this device has other keys than the server": both sides must be known. A failed read proves
/// nothing and must not lead to a repair offer.
public enum DeviceKeyComparison {
    public static func different(local: String?, server: ServerDeviceKey?) -> Bool? {
        guard let local, !local.isEmpty, let server, !server.ed25519.isEmpty else { return nil }
        return local != server.ed25519
    }
}

/// The data-safety gate in front of the new session: the backup must be enabled and every local room key uploaded
/// before anything about this device may change.
public enum StoreRebuildGate {
    public enum Decision: Equatable, Sendable {
        case allowed
        case backupNotEnabled
        case uploadNotComplete
    }

    public static func decide(backupEnabled: Bool, uploadSucceeded: Bool) -> Decision {
        guard backupEnabled else { return .backupNotEnabled }
        return uploadSucceeded ? .allowed : .uploadNotComplete
    }
}
