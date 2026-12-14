import MNMatrix
import SwiftUI

/// One bubble content for a message this device cannot decrypt: the short "waiting" state offers a retry, the
/// permanent state says the key is missing and offers none. Mac and iPhone show the same text from the same rule.
struct SchluesselHinweisAnsicht: View {
    let notice: KeyNotice
    let eigen: Bool
    var kompakt = false
    /// What the last retry tried and produced ("Schlüssel wird aus der Sicherung geladen …", "… enthält ihn nicht").
    /// Nil before a run and where no chat is behind the row.
    var status: String?
    /// Nil only in the lab: without a conversation there is nothing to retry.
    var erneutVersuchen: (() -> Void)?

    private var farbe: Color { eigen ? Theme.metaOwn : Theme.textSecondary }

    var body: some View {
        if notice.canRetry, let erneutVersuchen {
            Button(action: erneutVersuchen) {
                inhalt
            }
            .buttonStyle(.plain)
            .help("Erneut versuchen")
            .accessibilityLabel("\(notice.headline). \(notice.detail ?? "") Erneut versuchen.")
            .accessibilityIdentifier("message.key.retry")
        } else {
            inhalt
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(notice.headline). \(notice.detail ?? "")")
                .accessibilityIdentifier("message.key.missing")
        }
    }

    private var inhalt: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: notice.symbol)
                .font(.system(size: kompakt ? 12 : 13))
                .foregroundStyle(farbe)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: notice.canRetry ? 2 : 1) {
                Text(notice.headline)
                    .font(.system(size: kompakt ? 13 : 13, weight: .medium))
                    .foregroundStyle(farbe)
                    .multilineTextAlignment(.leading)
                if let detail = notice.detail {
                    Text(detail)
                        .font(.system(size: kompakt ? 11.5 : 12))
                        .foregroundStyle(farbe.opacity(0.85))
                        .multilineTextAlignment(.leading)
                        // Same rule as the status line: the row explains itself instead of ending in an ellipsis.
                        .fixedSize(horizontal: false, vertical: true)
                }
                if status != nil || (notice.canRetry && erneutVersuchen != nil) {
                    // The line changes with every automatic attempt. Its room stays the same, so the text a reader
                    // has below this row does not move (#107).
                    ZStack(alignment: .topLeading) {
                        statusZeile(SchluesselRettung.laengsterText).hidden()
                        if let status {
                            statusZeile(status).accessibilityIdentifier("message.key.status")
                        }
                    }
                }
                if notice.canRetry, erneutVersuchen != nil {
                    Text("Erneut versuchen")
                        .font(.system(size: kompakt ? 11.5 : 12, weight: .semibold))
                        .foregroundStyle(Theme.cyan)
                }
            }
        }
    }

    private func statusZeile(_ text: String) -> some View {
        Text(text)
            .font(.system(size: kompakt ? 11.5 : 12))
            .foregroundStyle(Theme.cyan.opacity(0.9))
            .multilineTextAlignment(.leading)
            // The outcome is the point of the line: wrap it instead of cutting it with an ellipsis.
            .fixedSize(horizontal: false, vertical: true)
    }
}
