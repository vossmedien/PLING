import MNMatrix
import os
import SwiftUI

/// Brings a chat to the place it opens at, the first unread message or the end, and keeps it there while it opens.
///
/// Rows of a lazy stack have estimated heights and arrive in batches, so one `scrollTo` lands off the target.
/// The jump repeats per batch until it ran all its rounds once, instead of waiting a guessed time. Then the hold is
/// over (`Markenhalt`): a message that arrives or is sent later must not pull the chat back up to its marker
/// (issues #77 and #79).
struct ChatAmEndeHalten: ViewModifier {
    let aktiv: Bool
    /// The opening still runs (`ChatStartposition.offen`): a marker that finds its place later starts no hold.
    var offen = true
    let zeilen: Int
    let proxy: ScrollViewProxy
    var ziel = "bottom"
    var anker = UnitPoint.bottom
    /// Bumped by the jump button: the same rows may need another run when the reader comes back from above.
    var sprung = 0
    /// An older page shifts the marker. Only an unfinished opening may repeat that jump.
    var korrektur = 0
    /// Names the chat when one view shows several in turn (iPhone: from a found message to the live chat). Another
    /// chat opens anew: the hold of the one before, landed or taken over, is not its own.
    var chat: ObjectIdentifier?
    /// Nothing reports that a row is at the top, so a jump there takes all its rounds.
    @Binding var amEnde: Bool
    @Binding var nutzerRollt: Bool
    /// Over once the hold landed or the reader took over. From then on new rows, older pages loaded while scrolling
    /// up or late receipts never pull the chat back; only `sprung` starts a new hold.
    @State private var halt = Markenhalt()
    /// Called once per gesture that really moved the chat (`LeserGeste`): a tap or a resting touch does not.
    var leserUebernimmt: () -> Void = {}
    /// Called once the hold ran all its rounds: the chat stands at its target (a warm chat's marker, `markeErreicht`).
    var gehalten: () -> Void = {}
    @State private var geste = LeserGeste()

    // A marker may replace a placeholder without changing the number of rows. The new
    // target must both cancel the old task and start another one, in that order (#92).
    private struct Lauf: Equatable {
        let aktiv: Bool
        let rollt: Bool
        let offen: Bool
        let zeilen: Int
        let ziel: String
        let sprung: Int
        let korrektur: Int
        let chat: ObjectIdentifier?
    }

    @State private var letzterSprung = 0
    @State private var letzteKorrektur = 0
    @State private var letztesZiel: String?
    @State private var letzterChat: ObjectIdentifier?

    func body(content: Content) -> some View {
        content
        .onScrollPhaseChange { _, phase, kontext in
            let flaeche = kontext.geometry
            let oben = Double(flaeche.visibleRect.minY)
            let unten = Double(flaeche.contentSize.height - flaeche.visibleRect.maxY)
            laborFolgen("geste phase=\(phase) oben=\(Int(oben)) unten=\(Int(unten))")
            if geste.phase(LeserGeste.Phase(phase), oben: oben, unten: unten) {
                halt.leserRollt()
                leserUebernimmt()
            }
            if phase == .tracking || phase == .interacting || phase == .decelerating {
                nutzerRollt = true
            }
            // Back to rest: the reader decides again whether the chat follows the newest message or not.
            if phase == .idle { nutzerRollt = false }
        }
        .task(id: Lauf(aktiv: aktiv, rollt: nutzerRollt, offen: offen, zeilen: zeilen, ziel: ziel,
                       sprung: sprung, korrektur: korrektur, chat: chat)) {
            guard !Task.isCancelled else { return }
            if letzterChat != chat {
                letzterChat = chat
                halt = Markenhalt()
                letzterSprung = 0
            }
            // A late read marker can replace the temporary end, or disappear on a warm reopen.
            if letzteKorrektur != korrektur || letztesZiel != ziel {
                letztesZiel = ziel
                letzteKorrektur = korrektur
                halt = Markenhalt()
            }
            if letzterSprung != sprung {
                letzterSprung = sprung
                halt.neuerSprung()
            }
            guard halt.darfLaufen(aktiv: aktiv, offen: offen, zeilen: zeilen, nutzerRollt: nutzerRollt) else { return }
            for runde in 0 ..< 4 {
                laborFolgen("halten runde=\(runde) zeilen=\(zeilen)")
                proxy.scrollTo(ziel, anchor: anker)
                try? await Task.sleep(for: .milliseconds(16))
                if Task.isCancelled || !halt.laeuft || (runde >= 2 && amEnde) { return }
            }
            halt.gelandet()
            laborFolgen("halten gelandet zeilen=\(zeilen)")
            gehalten()
        }
    }
}

extension ScrollViewProxy {
    /// Measuring before the animation would use the temporary bottom while history is still loading.
    @MainActor func zeigeImChat(_ id: String, in chat: ConversationModel, messen: @escaping () -> Void) {
        withAnimation(completionCriteria: .removed) {
            scrollTo(id, anchor: .center)
        } completion: {
            guard chat.markeAusstehend else { return }
            messen()
            chat.markeErreicht()
        }
    }
}

/// Lab only (`MN_DEBUG_FOLGEN=1`): one line per follow decision, positions in points, never content.
func laborFolgen(_ zeile: @autoclosure () -> String) {
    #if DEBUG
    guard ProcessInfo.processInfo.environment["MN_DEBUG_FOLGEN"] == "1" else { return }
    let text = zeile()
    print("labor.folgen \(text)")
    // The iPhone lab reads the app's log, not its standard output.
    laborProtokoll.info("labor.folgen \(text, privacy: .public)")
    #endif
}

#if DEBUG
private let laborProtokoll = Logger(subsystem: "org.example.pling", category: "labor")
#endif

extension LeserGeste.Phase {
    init(_ phase: ScrollPhase) {
        switch phase {
        case .tracking: self = .beruehrt
        case .interacting: self = .bewegt
        case .decelerating: self = .gleitet
        case .animating: self = .animiert
        default: self = .ruhe
        }
    }
}
