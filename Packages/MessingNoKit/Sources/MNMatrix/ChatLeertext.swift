import Foundation
import MNSummary

/// The wording of an empty chat, in the chat's language. A bridged room that existed without history says why it
/// stays empty; a chat the user just started asks for the first message instead of blaming the bridge.
public enum ChatLeertext {
    public static func text(network: Network?, createdHere: Bool, language: SummaryLanguage) -> String {
        // Only a room from a bridge can lack a server-side history, and only one this app did not just create.
        if !createdHere, let network, network != .matrix {
            return language.isGerman
                ? "Für diesen Chat liegt kein Verlauf auf dem Server. Die Bridge kann ihn nicht nachladen."
                : "There is no history for this chat on the server. The bridge cannot load it."
        }
        return neutral(language: language)
    }

    /// Above the oldest row once the start is reached: a bridged room only holds what its bridge brought to the
    /// server (the WhatsApp bridge without backfill brings live messages only), so it says where the server's history
    /// ends instead of leaving an empty surface. It does not claim that something is missing: a chat begun after the
    /// bridge was connected, or one the bridge loaded to its start, is complete (review G3 W2). A Matrix room or a chat
    /// started here really starts there: no hint.
    public static func anfang(network: Network?, createdHere: Bool, language: SummaryLanguage) -> String? {
        guard !createdHere, let network, network != .matrix else { return nil }
        return language.isGerman ? "Weiter zurück liegt nichts auf dem Server." : "Nothing older on the server."
    }

    public static func neutral(language: SummaryLanguage) -> String {
        language.isGerman ? "Noch keine Nachrichten. Schreibe die erste." : "No messages yet. Write the first one."
    }
}
