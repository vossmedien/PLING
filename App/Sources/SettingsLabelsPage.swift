import MNCore
import MNMatrix
import SwiftUI

/// Einstellungen › Labels: die Labels des Kontos umbenennen, umfärben, löschen und neu anlegen.
/// Dieselbe Verwaltung wie am iPhone (`LabelVerwaltung`); sie gilt auf allen Geräten des Kontos.
struct SettingsLabelsPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            LabelVerwaltung(preferences: model.inbox.preferences)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}
