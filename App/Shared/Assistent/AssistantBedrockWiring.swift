import Foundation
import MNAccess
import MNAsk

/// This client does not share a keychain group with any other app.
enum AssistantBedrockWiring {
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
