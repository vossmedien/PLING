import MNMatrix
import SwiftUI

/// The bar above the composer while an own message is being edited: what is edited, how long the service still takes
/// the change, and the way out. One view for Mac and iPhone, so both say the same thing.
struct BearbeitenLeiste: View {
    let message: ChatMessage
    /// The service's window, e.g. „WhatsApp nimmt Änderungen nur innerhalb von 15 Minuten nach dem Senden an.“
    let hinweis: String?
    let onAbbrechen: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Rectangle().fill(Theme.cyan).frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                Label("Nachricht bearbeiten", systemImage: "pencil")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.cyan)
                Text(Antwortbezug.zitat(message))
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(2)
                if let hinweis {
                    Text(hinweis).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("composer.bearbeiten.hinweis")
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("composer.bearbeiten")
            Spacer(minLength: 4)
            Button(action: onAbbrechen) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(Theme.textSecondary)
                    #if os(iOS)
                    .frame(width: 44, height: 44)
                    #endif
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Bearbeiten abbrechen")
            .accessibilityLabel("Bearbeiten abbrechen")
            .accessibilityIdentifier("composer.bearbeiten.abbrechen")
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: 34)
    }
}

extension ConversationModel {
    /// The bar's line about the service window; nil where the bridge sets none.
    var bearbeitungsHinweis: String? {
        bearbeitungsregel.frist.map { Bearbeitungsregel.text(netz: summary?.network ?? .matrix, frist: $0) }
    }
}
