import MNCockpit
import MNMatrix
import SwiftUI

/// A change of room or pinned device needs explicit consent for the exact registration shown.
struct CockpitWechsel: ViewModifier {
    let candidate: CockpitRegistration?
    let confirm: (CockpitRegistration) async -> Bool
    @State private var displayed: CockpitRegistration?
    @State private var failed = false

    func body(content: Content) -> some View {
        content
            .onChange(of: candidate, initial: true) { _, value in displayed = value }
            .alert("Cockpit neu verbinden?", isPresented: Binding(
                get: { displayed != nil }, set: { if !$0 { displayed = nil } }
            ), presenting: displayed) { registration in
                Button("Später", role: .cancel) {}
                Button("Verbinden") {
                    Task { if !(await confirm(registration)) { failed = true } }
                }
            } message: { registration in
                Text("Vergleiche den Prüfcode mit Pling am Mac unter Cockpit → An. Verbinde nur bei Übereinstimmung.\n\n\(registration.comparisonCode)")
            }
            .alert("Cockpit bleibt gesperrt", isPresented: $failed) {
                Button("Erneut prüfen") { displayed = candidate }
                Button("Später", role: .cancel) {}
            } message: {
                Text("Raum oder Dienst konnten nicht bestätigt werden. Prüfe die Verbindung und die Schlüssel in den Einstellungen.")
            }
    }
}
