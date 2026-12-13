import MNCore
import MNMatrix
import SwiftUI

#if os(iOS)
/// Wie die letzten Mitteilungen auf diesem iPhone ausgegangen sind: nur die Häufigkeit der Ergebniswörter, die die
/// Mitteilungserweiterung je Push ablegt. Sie sagt, warum eine Mitteilung „Neue Nachricht“ zeigte, ohne irgendetwas
/// vom Chat zu kennen. Der Mac hat keine Erweiterung und zeigt den Abschnitt nicht.
struct MitteilungsZustellung: View {
    @Environment(\.scenePhase) private var phase
    @State private var zeile: String?
    @State private var diagnose: [String] = []
    @State private var kopiert = false

    var body: some View {
        Section {
            Text(zeile ?? "Noch keine Mitteilung erfasst.")
                .font(.callout)
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("mitteilungen.ergebnisse")
            if zeile != nil {
                Button(kopiert ? "Kopiert" : "Zahlen kopieren") {
                    UIPasteboard.general.string = (["Pling Mitteilungen (nur Zahlen)"] + diagnose).joined(separator: "\n")
                    kopiert = true
                }
                .accessibilityIdentifier("mitteilungen.ergebnisse.kopieren")
            }
        } header: {
            Text("Zustellung")
        } footer: {
            Text("Zählt nur, wie die Mitteilungen ausgingen, zum Beispiel „entschlüsselt“ oder „Frist“. Kein Text, kein Name, keine Chat-Kennung.")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task(id: phase) { laden() }
    }

    private func laden() {
        zeile = MitteilungsErgebnisse.zeile()
        diagnose = MitteilungsErgebnisse.diagnoseZeilen()
        kopiert = false
    }
}
#endif
