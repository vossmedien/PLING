import SwiftUI

/// The one way into the assistant: a button right next to the search bar. It is not a room and not an overlay;
/// the chat behind it stays a normal chat with text and voice messages (N15, N16).
///
/// iPhone: the system puts the button into the bottom bar next to the search and gives it the same Liquid Glass
/// as the search. iOS 18 has no bottom search, so it sits in the top bar. Mac: it takes the look of the search
/// field it stands beside (`GlitchForm`, `Theme.bgBase`, `Theme.line`), highlights while the chat is open and
/// carries a small dot for an answer that arrived since the chat was last opened.
struct AssistantButton: View {
    var isSelected = false
    var hasUnread = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            #if os(macOS)
            // 44 pt target, the visible face stays on the search field's 30 pt line.
            Image(systemName: "sparkles")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.cyan)
                .frame(width: 30, height: 30)
                .background(GlitchForm(stufe: 4, ruhig: RuhigeDarstellung.shared.istAktiv)
                    .fill(isSelected ? Theme.selection : Theme.bgBase))
                .overlay(GlitchForm(stufe: 4, ruhig: RuhigeDarstellung.shared.istAktiv)
                    .stroke(isSelected ? Theme.cyan : Theme.line))
                .overlay(alignment: .topTrailing) { unreadDot }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            #else
            // The toolbar supplies the Liquid Glass; the target is 44 × 44 pt. No button style here: the default
            // toolbar style is what gives the button the same glass as the search.
            Image(systemName: "sparkles")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .overlay(alignment: .topTrailing) { unreadDot }
                .contentShape(Rectangle())
            #endif
        }
        #if os(macOS)
        .buttonStyle(.plain)
        .help("Assistent öffnen")
        #else
        // The toolbar can shrink a plain label to 36 pt; this keeps the whole 44 pt target.
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        #endif
        .accessibilityLabel("Assistent öffnen")
        .accessibilityHint("Chat mit dem Assistenten")
        .accessibilityValue(hasUnread ? "neue Antwort" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("assistant.open")
    }

    /// A quiet dot, not a counter: an answer arrived since the chat was last opened.
    @ViewBuilder
    private var unreadDot: some View {
        if hasUnread {
            Circle()
                .fill(Theme.magenta)
                .frame(width: 7, height: 7)
                .overlay(Circle().stroke(Theme.bgBase, lineWidth: 1))
                .offset(x: 2, y: -2)
                .accessibilityHidden(true)
        }
    }
}
