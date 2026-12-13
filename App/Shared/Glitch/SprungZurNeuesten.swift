import SwiftUI

/// Der Sprung ans Ende eines Chats: sichtbar, solange der Leser nicht unten steht.
///
/// Er nennt die Zahl der Nachrichten, die seit dem Verlassen des Endes ankamen. Als gewöhnlicher Knopf ist er
/// mit VoiceOver und per Tastatur bedienbar; auf dem Mac zusätzlich über ⌥⌘↓.
struct SprungZurNeuesten: View {
    /// Messages that arrived while the reader was away from the end; 0 keeps the label short.
    let neue: Int
    let springen: () -> Void

    private var beschriftung: String {
        neue > 0 ? "\(neue) neue Nachrichten" : "Neue Nachrichten"
    }

    private var vorlesen: String {
        neue > 0 ? "Zu den neuesten Nachrichten, \(neue) neue" : "Zu den neuesten Nachrichten"
    }

    var body: some View {
        Button(action: springen) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                Text(beschriftung)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
            }
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(Theme.cyan))
            .overlay(Capsule().stroke(Theme.onAccent.opacity(0.25)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(vorlesen)
        .accessibilityHint("Scrollt zum Ende des Chats")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("chat.jumpLatest")
        #if os(macOS)
        .help(vorlesen)
        .keyboardShortcut(.downArrow, modifiers: [.command, .option])
        #endif
    }
}
