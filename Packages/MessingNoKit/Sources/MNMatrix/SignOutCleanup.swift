import CoreSpotlight
import Foundation
import MNAccess
import MNCockpit
import UserNotifications
#if os(iOS)
import Intents
#endif

/// What a sign-out removes outside the Matrix store: the system keeps these after the session is gone.
public struct SignOutCleanup: Sendable {
    /// Keys of the protected account folder. The voice preview's key is listed here because its file lives in the
    /// same folder and must not outlive the account.
    public static let assistantKeyAccounts = ["history.key", "transcripts.key", "roomsettings.key",
                                              "audit.key", "limits.hmac", "sprachvorschau.key",
                                              "abschrift.key"]
    let removeDonations: @Sendable () async -> Void
    let removeNotifications: @Sendable () async -> Void
    let removeTemporaryMedia: @Sendable () -> Void
    let removeMCPData: @Sendable () async -> Void
    let removeAssistantData: @Sendable () -> Void
    let removeCockpitData: @Sendable () -> Void
    /// The server sign-out of a session that has no SDK client (`InboxModel.logout`). Only `.system` reaches the
    /// network; tests and labs make no request unless they pass one, so nothing resolves their invented hosts.
    let serverLogoutWithoutClient: @Sendable (StoredSession) async -> LogoutAnswer

    public init(removeDonations: @escaping @Sendable () async -> Void,
         removeNotifications: @escaping @Sendable () async -> Void,
         removeTemporaryMedia: @escaping @Sendable () -> Void,
         removeMCPData: @escaping @Sendable () async -> Void = {},
         removeAssistantData: @escaping @Sendable () -> Void = {},
         removeCockpitData: @escaping @Sendable () -> Void = {},
         serverLogoutWithoutClient: @escaping @Sendable (StoredSession) async -> LogoutAnswer = { _ in .failed }) {
        self.removeDonations = removeDonations
        self.removeNotifications = removeNotifications
        self.removeTemporaryMedia = removeTemporaryMedia
        self.removeMCPData = removeMCPData
        self.removeAssistantData = removeAssistantData
        self.removeCockpitData = removeCockpitData
        self.serverLogoutWithoutClient = serverLogoutWithoutClient
    }

    public static let system = SignOutCleanup(
        removeDonations: {
            #if os(iOS)
            // Sender names and pictures of communication notifications live in the system's donation store.
            try? await INInteraction.deleteAll()
            // A-36: the chat names Siri learned belong to the account as well.
            // Without the Siri entitlement (unsigned simulator build) the class raises; nothing to clear there.
            if SiriBerechtigung.vorhanden { INVocabulary.shared().removeAllVocabularyStrings() }
            #endif
            // A-43: Pling indexes nothing in Spotlight (source test `SiriDatenschutzQuelltest`); this clears what an
            // earlier build or the system may have kept for the app, so no chat outlives the account there.
            try? await CSSearchableIndex.default().deleteAllSearchableItems()
        },
        removeNotifications: {
            let center = UNUserNotificationCenter.current()
            center.removeAllDeliveredNotifications()
            center.removeAllPendingNotificationRequests()
        },
        removeTemporaryMedia: {
            removeMedia(in: FileManager.default.temporaryDirectory)
            URLCache.shared.removeAllCachedResponses() // earlier versions went through it
        },
        removeMCPData: {
            // Grants and the protocol log belong to the account. The keychain keys go with them, so a later start
            // cannot read an older file with a key that was meant for this account.
            let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("PlingSource/mcp", isDirectory: true)
            let store = GrantStore(directory: directory)
            try? await store.reset()
            let audit = AuditLog(directory: directory)
            try? await audit.reset()
            try? FileManager.default.removeItem(at: directory)
        },
        removeAssistantData: {
            // N12 and §10.6: the assistant's encrypted history, the transcript cache and the N11 sync key belong to
            // the account. The folder goes, and the keys with it.
            let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("PlingSource/assistant", isDirectory: true)
            try? FileManager.default.removeItem(at: directory)
            let secrets = SchluesselSpeicher.geheimerSpeicher(service: "org.example.pling.source.assistant")
            for account in Self.assistantKeyAccounts { secrets.delete(account) }
        },
        removeCockpitData: {
            // The cockpit chat's local history and its key belong to the account. The service's own state in the
            // same folder is not this clean-up's to remove (`removeCockpitAppData`).
            removeCockpitAppData(in: CockpitPaths.standard.directory)
            SchluesselSpeicher.geheimerSpeicher(service: "org.example.pling.source.cockpit")
                .delete("cockpit.state.key")
            UserDefaults.standard.removeObject(forKey: "messingno.cockpit.room")
            UserDefaults.standard.removeObject(forKey: "messingno.cockpit.service")
        },
        serverLogoutWithoutClient: { await InboxModel.abmeldenOhneClient($0) })

    /// Removes Pling's own cockpit history from the cockpit folder and nothing else. The Mac service keeps its state
    /// in the same folder (`dienst/` with its configuration and SDK store, `dienst.sock`) and its session, store key
    /// and recovery key in its own keychain service. The two halves go together, in the service's sign-out
    /// (`abmelden` over the socket, ARCHITEKTUR §1.2, which the app's sign-out asks for first), or stay together:
    /// a service that could not be reached keeps a state it can still run or be signed out with.
    /// Product 16.11.: this clean-up removed the whole folder and left the keychain; from its next start on the
    /// service had a session without configuration or store, no connection, and said nothing.
    public static func removeCockpitAppData(in directory: URL) {
        try? FileManager.default.removeItem(at: CockpitPaths(directory: directory).stateFile)
    }

    func run() async {
        await removeDonations()
        await removeNotifications()
        removeTemporaryMedia()
        await removeMCPData()
        removeAssistantData()
        removeCockpitData()
    }

    /// Decrypted attachments, recordings and camera shots. On the Mac the temporary directory is shared with every
    /// other program of the user, so only the exact `<prefix>-<UUID>` names this app generates go.
    /// Removes this app's decrypted media from a directory. Public so the app can clear leftovers of a
    /// crashed or force-quit earlier run at start; the name filter keeps foreign files untouched.
    public static func removeMedia(in directory: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where isOwnMedia(name) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
        // The SDK's protected working folder: the decrypted temporary file may outlive a crash.
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("pling-source-mn-medien", isDirectory: true))
    }

    static func isOwnMedia(_ name: String) -> Bool {
        let uuid = "[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}"
        return name.range(of: "^pling-source-(mn|mn-frame|mn-speech|mn-share|messingno|messingno-bildeditor|foto|video|kamera)-\(uuid)", options: .regularExpression) != nil
    }
}
