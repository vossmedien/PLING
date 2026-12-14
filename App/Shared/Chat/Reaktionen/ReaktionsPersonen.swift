import MNCore
import MNMatrix
import SwiftUI

/// Who reacted, one line per emoji, in the message menu of Mac and iPhone (#106). Nothing without known names.
struct ReaktionsPersonen: View {
    let reaktionen: [ChatMessage.Reaction]
    let namen: (ChatMessage.Reaction) -> [String]
    /// Lists everyone, as the chip does.
    var alle = false

    /// A large group would push the actions out of the message menu.
    private static let hoechstens = 12

    private func zeile(_ namen: [String]) -> String {
        guard !alle else { return namen.joined(separator: ", ") }
        let rest = namen.count - Self.hoechstens
        let gezeigt = namen.prefix(Self.hoechstens).joined(separator: ", ")
        return rest > 0 ? "\(gezeigt) und \(rest) weitere" : gezeigt
    }

    var body: some View {
        let zeilen = reaktionen.map { (emoji: $0.key, namen: namen($0)) }.filter { !$0.namen.isEmpty }
        if !zeilen.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(zeilen, id: \.emoji) { eintrag in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(eintrag.emoji)
                        Text(zeile(eintrag.namen))
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.footnote)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(eintrag.emoji) von \(zeile(eintrag.namen))")
                    .accessibilityIdentifier("reaktion.personen.\(eintrag.emoji)")
                }
            }
        }
    }
}

/// One chip of the badge. A tap sets or removes the own reaction; holding it on the iPhone shows who reacted and
/// leaves the reaction alone. The Mac names them under the pointer; its right click opens the message menu.
struct ReaktionsKnopf<Beschriftung: View>: View {
    let reaktion: ChatMessage.Reaction
    let namen: [String]
    let onWaehlen: (String) -> Void
    @ViewBuilder let beschriftung: Beschriftung
    #if os(iOS)
    /// A button also fires when a hold ends; the hold must not set or remove a reaction.
    @State private var gehalten = false
    @State private var zeigtNamen = false
    #endif

    var body: some View {
        #if os(iOS)
        Button {
            if gehalten { gehalten = false } else { onWaehlen(reaktion.key) }
        } label: { beschriftung }
            .buttonStyle(.plain)
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.35).onEnded { _ in
                guard !namen.isEmpty else { return }
                gehalten = true
                zeigtNamen = true
            })
            .accessibilityAction(named: "Wer hat reagiert") { if !namen.isEmpty { zeigtNamen = true } }
            .popover(isPresented: $zeigtNamen) {
                // A few names take their own height; only a long list scrolls.
                let liste = ReaktionsPersonen(reaktionen: [reaktion], namen: { _ in namen }, alle: true).padding(14)
                ViewThatFits(in: .vertical) {
                    liste
                    ScrollView { liste }
                }
                .frame(minWidth: 120, maxWidth: 300, maxHeight: 320)
                .presentationCompactAdaptation(.popover)
                .onDisappear { gehalten = false }
            }
        #else
        Button { onWaehlen(reaktion.key) } label: { beschriftung }
            .buttonStyle(.plain)
            .help(namen.joined(separator: ", "))
        #endif
    }
}

extension View {
    /// The badge on a bubble's or album's lower edge, the same on Mac and iPhone.
    func reaktionsAbzeichen(_ message: ChatMessage, eigen: Bool, in conversation: ConversationModel) -> some View {
        overlay(alignment: eigen ? .bottomTrailing : .bottomLeading) {
            if !message.reactions.isEmpty {
                ReaktionsAbzeichen(reaktionen: message.reactions, namen: conversation.reaktionsNamen) { key in
                    Task { await conversation.toggleReaction(key, on: message) }
                }
                .offset(x: eigen ? ReaktionsAbzeichenLayout.seitenVersatz : -ReaktionsAbzeichenLayout.seitenVersatz)
            }
        }
    }
}
