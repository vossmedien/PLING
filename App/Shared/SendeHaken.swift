import MNMatrix
import SwiftUI

/// State of an own message at its entry: on its way, sent, delivered, read or failed.
///
/// The states differ in shape and number, not only in colour: one check = sent, two checks = delivered, two checks
/// in the theme's accent = read, a warning = failed. Matrix has no delivery receipt of its own; without a bridge
/// signal the message stays at "sent" (`NachrichtStatus.ableiten`).
struct SendeHaken: View {
    let message: ChatMessage
    /// Lab only: a fixed state for the status proof; nil derives it from the message.
    var erzwungen: NachrichtStatus?

    init(message: ChatMessage, erzwungen: NachrichtStatus? = nil) {
        self.message = message
        self.erzwungen = erzwungen
    }

    var body: some View {
        switch status {
        case .gesendet:
            Image(systemName: "checkmark")
                .foregroundStyle(Theme.textSecondary)
                .accessibilityLabel(NachrichtStatus.gesendet.vorlesen)
                .accessibilityIdentifier("message.status.gesendet")
        case .zugestellt:
            doppelhaken(farbe: Theme.textSecondary)
                .accessibilityLabel(NachrichtStatus.zugestellt.vorlesen)
                .accessibilityIdentifier("message.status.zugestellt")
        case .gelesen:
            doppelhaken(farbe: Theme.cyan)
                .accessibilityLabel(NachrichtStatus.gelesen.vorlesen)
                .accessibilityIdentifier("message.status.gelesen")
        case .fehlgeschlagen:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Theme.error)
                .accessibilityLabel(NachrichtStatus.fehlgeschlagen.vorlesen)
                .accessibilityIdentifier("message.status.fehler")
        case .wirdGesendet:
            if let fortschritt = message.sendFortschritt {
                // The SDK knows the upload progress of a media message; show it instead of a bare clock.
                HStack(spacing: 4) {
                    ProgressView(value: fortschritt).frame(width: 36).controlSize(.mini)
                    Text("\(Int((fortschritt * 100).rounded())) %")
                }
                .accessibilityLabel("wird gesendet, \(Int((fortschritt * 100).rounded())) Prozent")
                .accessibilityIdentifier("message.status.unterwegs")
            } else {
                Image(systemName: "clock")
                    .accessibilityLabel(NachrichtStatus.wirdGesendet.vorlesen)
                    .accessibilityIdentifier("message.status.unterwegs")
            }
        }
    }

    private var status: NachrichtStatus {
        if let erzwungen { return erzwungen }
        #if DEBUG
        // Lab only: one forced state for the visual check of a state no local receipt can produce (zugestellt).
        if let roh = ProcessInfo.processInfo.environment["MN_DEBUG_STATUS"], let erzwungen = Self.laborStatus(roh) {
            return erzwungen
        }
        #endif
        return NachrichtStatus.ableiten(sendeZustand: message.sendState, hatEreignis: message.eventID != nil,
                                        leser: message.readBy.count)
    }

    #if DEBUG
    /// Lab only: `MN_DEBUG_STATUS=zugestellt|gesendet|gelesen|fehlgeschlagen|unterwegs`.
    static func laborStatus(_ roh: String) -> NachrichtStatus? {
        switch roh {
        case "gesendet": .gesendet
        case "zugestellt": .zugestellt
        case "gelesen": .gelesen
        case "fehlgeschlagen": .fehlgeschlagen
        case "unterwegs": .wirdGesendet
        default: nil
        }
    }
    #endif

    /// Two checks drawn closer together than the text allows: the WhatsApp double check.
    private func doppelhaken(farbe: Color) -> some View {
        HStack(spacing: -5) {
            Image(systemName: "checkmark")
            Image(systemName: "checkmark")
        }
        .foregroundStyle(farbe)
        .accessibilityElement(children: .ignore)
    }
}
