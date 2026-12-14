import Foundation
import MNAccess
import MNAsk

/// One place for the Bedrock wiring of both apps. The keychain group is the shared group named in the entitlements;
/// when the build cannot use it, `BedrockKeyStore` keeps the key on this device and says so in the settings.
enum AssistantBedrockWiring {
    /// Must match `keychain-access-groups` in `App/MessingNo.entitlements` and `iOS/MessingNo.entitlements`.
    static let accessGroup: String? = nil

    static func keyStore() -> BedrockKeyStore {
        .keychain(accessGroup: accessGroup)
    }

    static func model(_ store: BedrockKeyStore) -> BedrockChatModel {
        BedrockChatModel(keyProvider: { store.read() }, configuration: configuration())
    }

    /// `MN_BEDROCK_BASE_URL` points a **lab** process at the stub server, and only at a loopback address. The real
    /// app ignores it and always uses the fixed HTTPS endpoint.
    static func configuration() -> BedrockConfiguration {
        let isLabor = SchluesselSpeicher.auswahl(.aktuell) == .arbeitsspeicher
        if let url = BedrockConfiguration.labBaseURL(ProcessInfo.processInfo.environment["MN_BEDROCK_BASE_URL"],
                                                    isLabor: isLabor) {
            return BedrockConfiguration(baseURL: url)
        }
        return BedrockConfiguration()
    }
}
