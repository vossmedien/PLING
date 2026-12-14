import MNCore
import MNMatrix
import SwiftUI

/// The horizontal reaction row of one message: the device's frequent emoji first, filled with the standard row, and a
/// plus at the end for every emoji. Mac and iPhone use this one view, so both keep the same order, marks and limits.
struct Reaktionsleiste: View {
    let message: ChatMessage
    let regel: Reaktionsregel
    var kompakt = false
    let onWaehlen: (String) -> Void
    let onAlle: () -> Void

    private var groesse: CGFloat { kompakt ? 26 : 30 }
    private var schrift: CGFloat { kompakt ? 17 : 19 }

    private var eigene: [String] {
        message.reactions.filter(\.mine).map(\.key)
    }

    /// The allowed emoji replace the standard row when the service restricts the set.
    private var standard: [String] {
        let basis = regel.erlaubte.isEmpty ? ReaktionsleisteRegel.standard : regel.erlaubte
        return basis.filter(regel.erlaubt)
    }

    private var eintraege: [String] {
        let haeufig = Reaktionshaeufigkeit.geraet.haeufigste(max: 6).filter(regel.erlaubt)
        return ReaktionsleisteRegel.eintraege(haeufig: haeufig, standard: standard, eigene: eigene)
    }

    private func istEigene(_ emoji: String) -> Bool { Reaktionen.istEigene(emoji, in: eigene) }

    var body: some View {
        if regel.verfuegbar {
            HStack(spacing: 1) {
                ForEach(eintraege, id: \.self) { emoji in
                    Button { onWaehlen(Reaktionen.schluessel(fuer: emoji, eigene: eigene)) } label: {
                        Text(emoji)
                            .font(.system(size: schrift))
                            .frame(width: groesse, height: groesse)
                            .background(Capsule().fill(istEigene(emoji) ? Theme.selection : .clear))
                            .overlay(Capsule().stroke(istEigene(emoji) ? Theme.cyan : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(istEigene(emoji) ? "Reaktion \(emoji), von dir gewählt" : "Reaktion \(emoji)")
                    .accessibilityHint(istEigene(emoji) ? "Entfernt deine Reaktion." : "Setzt diese Reaktion.")
                    .accessibilityIdentifier("reaktion.\(emoji)")
                }
                Divider().frame(height: groesse * 0.62)
                Button(action: onAlle) {
                    Image(systemName: "plus")
                        .font(.system(size: kompakt ? 11 : 13, weight: .bold))
                        .frame(width: groesse, height: groesse)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Alle Emojis")
                .accessibilityHint("Öffnet die vollständige Auswahl mit Suche und Hautfarben.")
                .accessibilityIdentifier("reaktion.mehr")
            }
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
            .background(Capsule().fill(Theme.bgElevated))
            .overlay(Capsule().stroke(Theme.line))
            .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
        } else {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised")
                Text(regel.hinweis ?? "Reaktionen sind in diesem Chat nicht verfügbar.")
            }
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.textSecondary)
            .accessibilityIdentifier("reaktion.nichtVerfuegbar")
        }
    }
}

/// The full emoji selection behind „+“. It is the shared `EmojiAuswahl`: the same catalogue, the same search
/// (`EmojiSuche`), the same hits and order, the same skin tones and keyboard handling as the composer picker. The
/// service's allowed set is checked on the final form with skin tone. Nothing is downloaded at runtime.
struct ReaktionsAuswahl: View {
    let regel: Reaktionsregel
    let onWaehle: (String) -> Void
    let onSchliessen: () -> Void

    var body: some View {
        EmojiAuswahl(
            titel: "Alle Emojis",
            untertitel: "\(EmojiKatalog.anzahl) Emojis · \(EmojiKatalog.basisAnzahl) Grundformen",
            erlaubt: { regel.erlaubt($0) },
            hinweis: regel.hinweis,
            breite: 330,
            hoehe: 420,
            kennung: "reaktion",
            onWaehle: onWaehle,
            onSchliessen: onSchliessen)
    }
}

/// One entry of the message menu below the bar (Antworten, Kopieren, …). The closure closes the menu first.
struct ReaktionsAktion: Identifiable {
    let id = UUID()
    let titel: String
    let symbol: String
    let ausfuehren: () -> Void
}

/// The bar with the service hint and the message actions. Mac, iPhone and the lab share this menu, so the popover
/// behaves the same everywhere and every action closes it.
struct ReaktionsMenue: View {
    let message: ChatMessage
    let regel: Reaktionsregel
    let onWaehlen: (String) -> Void
    let onAlle: () -> Void
    var aktionen: [ReaktionsAktion] = []
    var namen: (ChatMessage.Reaction) -> [String] = { _ in [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Reaktionsleiste(message: message, regel: regel, onWaehlen: onWaehlen, onAlle: onAlle)
            ReaktionsPersonen(reaktionen: message.reactions, namen: namen)
            if regel.verfuegbar, let hinweis = regel.hinweis {
                Text(hinweis).font(.system(size: 10.5)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("reaktion.hinweis")
            }
            if !aktionen.isEmpty {
                Divider()
                ForEach(aktionen) { aktion in
                    Button { aktion.ausfuehren() } label: {
                        Label(aktion.titel, systemImage: aktion.symbol)
                            .font(.system(size: 12.5))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("reaktion.aktion.\(aktion.titel)")
                }
            }
        }
        .padding(10)
        .frame(width: 250, alignment: .leading)
        .background(Theme.bgBase)
    }
}

#if os(macOS)
/// Catches only the right mouse button on a message row, so the bar opens at the message like on the iPhone while left
/// clicks, text selection and the scroll wheel stay with the content.
struct RechtsklickFang: NSViewRepresentable {
    let oeffnen: () -> Void

    func makeNSView(context: Context) -> NSView { Ansicht(oeffnen: oeffnen) }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? Ansicht)?.oeffnen = oeffnen
    }

    final class Ansicht: NSView {
        var oeffnen: () -> Void

        init(oeffnen: @escaping () -> Void) {
            self.oeffnen = oeffnen
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        /// The lab panel is not key; the first click must still reach the handler instead of only activating it.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            // During a right click AppKit asks for the hit view before the handler runs. The event type is the direct
            // answer; the pressed button covers a hit test that runs without `currentEvent`.
            let rechts = NSApp.currentEvent?.type == .rightMouseDown || NSEvent.pressedMouseButtons & 0x2 != 0
            return rechts ? self : nil
        }

        override func rightMouseDown(with event: NSEvent) { oeffnen() }
    }
}
#endif

/// A message's reactions as one small badge that sticks to the bubble's lower edge. Placement comes from
/// `ReaktionsAbzeichenLayout`, so Mac, iPhone and the lab share offset, overlap and bottom room. The badge measures
/// itself: Dynamic Type may change its height, and the offset keeps the visible top three points inside the bubble.
struct ReaktionsAbzeichen: View {
    let reaktionen: [ChatMessage.Reaction]
    /// Who set a reaction; the chip names them (`ReaktionsKnopf`).
    var namen: (ChatMessage.Reaction) -> [String] = { _ in [] }
    let onWaehlen: (String) -> Void
    @State private var hoehe: CGFloat = 0

    /// iPhone gets an invisible strip below each chip so one target reaches the 44 pt minimum; Mac needs none.
    private var trefferUnten: CGFloat {
        #if os(iOS)
        ReaktionsAbzeichenLayout.trefferUntenIPhone
        #else
        0
        #endif
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(reaktionen, id: \.key) { reaktion in
                ReaktionsKnopf(reaktion: reaktion, namen: namen(reaktion), onWaehlen: onWaehlen) {
                    HStack(spacing: 2) {
                        Text(reaktion.key).font(.caption)
                        Text("\(reaktion.count)")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(reaktion.mine ? Theme.cyan : Theme.textSecondary)
                    }
                    .lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Theme.bgElevated))
                    .overlay(Capsule().stroke(reaktion.mine ? Theme.cyan : Theme.line))
                    // Part of the button label: taps just below the chip still hit it.
                    .padding(.bottom, trefferUnten)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Reaktion \(reaktion.key), \(reaktion.count)\(reaktion.mine ? ", von dir gewählt" : "")")
                .accessibilityValue(namen(reaktion).joined(separator: ", "))
                .accessibilityHint(reaktion.mine ? "Entfernt deine Reaktion." : "Setzt diese Reaktion.")
            }
        }
        // Its own ideal width, not the bubble's: under a short bubble ("Ok" with three reactions) the overlay offered
        // less room and the chips cut their emoji in half. The badge may reach past the bubble's inner edge.
        .fixedSize()
        .padding(.horizontal, 2)
        .background(GeometryReader { geometrie in
            Color.clear
                .onAppear { hoehe = geometrie.size.height }
                .onChange(of: geometrie.size.height) { _, neu in hoehe = neu }
        })
        .offset(y: ReaktionsAbzeichenLayout.versatzY(gesamtHoehe: hoehe))
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .animation(.easeInOut(duration: 0.22), value: reaktionen)
    }
}
