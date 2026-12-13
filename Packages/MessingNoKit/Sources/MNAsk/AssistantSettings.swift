import Foundation

/// The assistant's switches. `enabled` is the „Fragen an die KI“ switch and starts off. `cloudEnabled` is N13 and
/// starts off too: Private Cloud Compute is never a default, and it never unlocks more rooms.
public struct AssistantSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var cloudEnabled: Bool
    public var retentionDays: Int
    /// F3: include voice messages from other chats, on request and on device only.
    public var voiceInAnswers: Bool
    /// N17: use the external provider when a key is stored. Mirrors the signed switch; the signed file wins.
    public var externalAI: Bool

    public init(enabled: Bool = false, cloudEnabled: Bool = false, retentionDays: Int = 30,
                voiceInAnswers: Bool = false, externalAI: Bool = false) {
        self.enabled = enabled
        self.cloudEnabled = cloudEnabled
        self.retentionDays = min(90, max(1, retentionDays))
        self.voiceInAnswers = voiceInAnswers
        self.externalAI = externalAI
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, cloudEnabled, retentionDays, voiceInAnswers, externalAI
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        cloudEnabled = try container.decodeIfPresent(Bool.self, forKey: .cloudEnabled) ?? false
        retentionDays = try container.decodeIfPresent(Int.self, forKey: .retentionDays) ?? 30
        voiceInAnswers = try container.decodeIfPresent(Bool.self, forKey: .voiceInAnswers) ?? false
        externalAI = try container.decodeIfPresent(Bool.self, forKey: .externalAI) ?? false
    }
}

/// Whether a speech model may be downloaded without asking. The assistant never installs one silently; the chat's
/// own transcription path may.
public enum SpeechAssetPolicy {
    public static func missing(installed: Set<String>, wanted: Set<String>) -> Set<String> {
        wanted.subtracting(installed)
    }

    public static func mayInstallSilently(isAssistant: Bool) -> Bool { !isAssistant }
}

/// Small settings file next to the history. Switches only, no message content.
public actor AssistantSettingsStore {
    private let paths: AssistantPaths
    private var cached: AssistantSettings?

    public init(paths: AssistantPaths = .standard) {
        self.paths = paths
    }

    public func load() -> AssistantSettings {
        if let cached { return cached }
        guard let data = try? Data(contentsOf: paths.settingsFile),
              let decoded = try? JSONDecoder().decode(AssistantSettings.self, from: data) else {
            let defaults = AssistantSettings()
            cached = defaults
            return defaults
        }
        cached = decoded
        return decoded
    }

    @discardableResult
    public func update(_ change: @Sendable (inout AssistantSettings) -> Void) -> AssistantSettings {
        var settings = load()
        change(&settings)
        settings.retentionDays = min(90, max(1, settings.retentionDays))
        cached = settings
        do {
            try paths.prepareDirectory()
            let data = try JSONEncoder().encode(settings)
            try data.write(to: paths.settingsFile, options: [.atomic, .completeFileProtection])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.settingsFile.path)
        } catch {
            // A switch that cannot be written stays as it was in memory; the next start shows the old value.
        }
        return settings
    }

    public func invalidate() {
        cached = nil
    }
}
