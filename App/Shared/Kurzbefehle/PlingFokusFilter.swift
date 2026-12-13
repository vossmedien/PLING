import AppIntents
import MNMatrix

extension Notification.Name {
    nonisolated static let messingNoFocusChanged = Notification.Name("messingno.focusChanged")
}

/// The stored choice of the focus filter and the one rule that applies it to the inbox, on the Mac and the iPhone.
enum PlingFokus {
    nonisolated static let schluessel = "messingno.focusProfile"

    @MainActor
    static func anwenden(auf inbox: InboxModel) {
        inbox.preferences.activeProfileID = UserDefaults.standard.string(forKey: schluessel)
    }
}

/// Lets a Focus ("Arbeit", "Privat") switch the inbox profile automatically, on the Mac and since A-42 on the iPhone.
struct MessingNoFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Pling-Profil"
    static let description = IntentDescription("Zeigt im Posteingang nur die Dienste dieses Fokus.")
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Pling-Profil"

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "Pling", subtitle: profileID.map { LocalizedStringResource(stringLiteral: $0) } ?? "Alle Dienste")
    }

    @Parameter(title: "Profil")
    var profileID: String?

    @Parameter(title: "Alle Dienste zeigen")
    var showAll: Bool?

    static var parameterSummary: some ParameterSummary {
        Summary("Pling: \(\.$profileID)")
    }

    func perform() async throws -> some IntentResult {
        if showAll == true {
            UserDefaults.standard.removeObject(forKey: PlingFokus.schluessel)
        } else {
            UserDefaults.standard.set(profileID, forKey: PlingFokus.schluessel)
        }
        await MainActor.run {
            NotificationCenter.default.post(name: .messingNoFocusChanged, object: nil)
        }
        return .result()
    }
}
