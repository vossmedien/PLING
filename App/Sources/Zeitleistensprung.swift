import MNCore
import MNMatrix
import SwiftUI

/// Brings the timeline to its end whenever `Zeitleistenende.sprung` is bumped. Its own view, so the bump re-runs
/// this body and not the timeline.
struct SprungAnsEnde: View {
    let ende: Zeitleistenende
    let proxy: ScrollViewProxy

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onChange(of: ende.sprung) { proxy.scrollTo("bottom", anchor: .bottom) }
    }
}

/// A warm chat that comes forward with nothing unread stands at its end again (`ConversationModel.endeSprung`,
/// issue #79): its hidden view kept the place the reader had scrolled to, also far above at old messages. Its own
/// view: a switch to a warm chat builds nothing, and reading the counter in the timeline would run its whole body.
struct RueckkehrAnsEnde: View {
    let conversation: ConversationModel
    let ende: Zeitleistenende
    let ruhe: () -> Void
    let sichtPruefen: () -> Void

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onChange(of: conversation.endeSprung) {
                ruhe()
                if ende.start.endeSprung() == .ansEnde {
                    laborFolgen("rueckkehr ans Ende")
                    ende.regel.ansEnde()
                    ende.sprung += 1
                }
                // A warm chat that returns already at its end fires no geometry change after `aufwachen` reset
                // `amEndeSichtbar`; re-measure once the unhidden view settled.
                DispatchQueue.main.async { sichtPruefen() }
            }
    }
}

/// The sentinel above the oldest loaded row: it loads the next older page. Its own view, so the facts it waits for
/// re-run only this row and not the timeline.
struct AeltereSeiteLader: View {
    let conversation: ConversationModel
    let ende: Zeitleistenende
    let nutzerRollt: Bool

    var body: some View {
        HStack { Spacer(); ProgressView().controlSize(.small); Spacer() }
            .padding(8)
            // Only while the reader is scrolling up, or while the rows cannot be scrolled at all
            // (ChatSichtbarkeit.aelterLaden). Without this gate the sentinel appeared at open and paged
            // through the whole history, each page re-laying the timeline.
            .task(id: "\(conversation.rows.count)-\(conversation.isLoadingOlder)-\(nutzerRollt)-\(ende.ungefuellt)") {
                // A failed page does not retry by itself: offline, the task would page again at once forever.
                guard ChatSichtbarkeit.sentinelLaedt(nutzerRollt: nutzerRollt, ungefuellt: ende.ungefuellt,
                                                     seiteGescheitert: conversation.aeltereSeiteGescheitert) else { return }
                ende.regel.aeltereSeite(unten: ende.inhaltUnten)
                await conversation.loadOlder()
            }
    }
}
