import MNCore
import MNMatrix
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Bot-Knöpfe unter einer Nachricht

/// The buttons a bot attached to a message (Telegram inline keyboard, WhatsApp buttons and lists), as native
/// buttons below the bubble's text. A Telegram reply keyboard is not drawn here but above the composer
/// (`BotAntworttastatur`). Docs: docs/bot-buttons-20261119/.
public struct BotKnopfLeiste: View {
    let message: ChatMessage
    let conversation: ConversationModel

    public init(message: ChatMessage, conversation: ConversationModel) {
        self.message = message
        self.conversation = conversation
    }

    public var body: some View {
        if let tastatur = message.botTastatur, tastatur.art != .antwort, !tastatur.reihen.isEmpty {
            let benutzt = BotKnoepfe.benutzterKnopf(message, in: conversation.botNachrichten)
            Group {
                if tastatur.art == .liste {
                    BotKnopfListe(message: message, tastatur: tastatur, conversation: conversation, benutzt: benutzt)
                } else {
                    VStack(spacing: 5) {
                        ForEach(Array(tastatur.reihen.enumerated()), id: \.offset) { _, reihe in
                            HStack(spacing: 5) {
                                ForEach(reihe) { knopf in
                                    BotKnopfTaste(knopf: knopf, message: message, tastatur: tastatur,
                                                  conversation: conversation, benutzt: benutzt)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 360)
            .accessibilityIdentifier("botknopf.leiste")
        }
    }
}

/// One button. Callback and text buttons send; a link opens; copy puts the text on the pasteboard.
struct BotKnopfTaste: View {
    let knopf: BotKnopf
    let message: ChatMessage
    let tastatur: BotTastatur
    let conversation: ConversationModel
    /// The button already answered on WhatsApp; all buttons of that message are then off.
    let benutzt: BotKnopf?
    var kompakt = false
    @Environment(\.openURL) private var openURL
    @State private var laeuft = false
    @State private var quittung: String?

    private var aktion: BotKnopfAktion { BotKnoepfe.aktion(knopf, tastatur: tastatur, eventID: message.eventID) }
    private var aus: Bool { aktion == .keine || benutzt != nil || laeuft }

    var body: some View {
        Button(action: tippen) {
            HStack(spacing: 5) {
                if laeuft {
                    ProgressView().controlSize(.mini)
                } else if let symbol {
                    Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                }
                Text(quittung ?? knopf.text)
                    .font(.system(size: kompakt ? 12.5 : 13, weight: .semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(aktion == .keine ? Theme.textSecondary : Theme.cyan)
            .padding(.horizontal, 8).padding(.vertical, kompakt ? 5 : 7)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 8).fill(benutzt?.nummer == knopf.nummer
                                                               ? Theme.cyan.opacity(0.18) : Theme.bgElevated))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(aus)
        .opacity(aus && benutzt?.nummer != knopf.nummer && !laeuft ? 0.55 : 1)
        .help(hilfe)
        .accessibilityLabel(knopf.text)
        .accessibilityHint(hilfe)
        .accessibilityIdentifier("botknopf.\(knopf.nummer)")
    }

    private var symbol: String? {
        if benutzt?.nummer == knopf.nummer { return "checkmark" }
        switch knopf.art {
        case .link: return knopf.url?.scheme == "tel" ? "phone" : "arrow.up.right.square"
        case .kopieren: return "doc.on.doc"
        case .spiel: return "gamecontroller"
        case .nichtUnterstuetzt: return "iphone"
        case .rueckruf, .text: return nil
        }
    }

    private var hilfe: String {
        switch aktion {
        case .oeffnen(let url): BotKnopfText.format("botknopf.link", url.host() ?? url.absoluteString)
        case .keine: BotKnopfText.wert("botknopf.nicht.verfuegbar")
        default: knopf.text
        }
    }

    private func tippen() {
        switch aktion {
        case .oeffnen(let url):
            openURL(url)
        case .kopieren(let text):
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            #else
            UIPasteboard.general.string = text
            #endif
            quittung = BotKnopfText.wert("botknopf.kopiert")
            Task {
                try? await Task.sleep(for: .seconds(2))
                quittung = nil
            }
        case .nummerAntworten, .textSenden:
            laeuft = true
            Task {
                let ok = await conversation.botKnopfGetippt(knopf, in: message)
                laeuft = false
                if ok, tastatur.netz == .telegram { quittung = BotKnopfText.wert("botknopf.gesendet") }
                // The confirmation is a short echo, the bot's answer or edit is the real result.
                try? await Task.sleep(for: .seconds(2))
                quittung = nil
            }
        case .keine:
            break
        }
    }
}

/// A WhatsApp list: one button opens the rows, grouped by section.
struct BotKnopfListe: View {
    let message: ChatMessage
    let tastatur: BotTastatur
    let conversation: ConversationModel
    let benutzt: BotKnopf?
    /// The row being sent: blocks a second pick until the own echo marks the list as used.
    @State private var gesendet: BotKnopf?

    var body: some View {
        Menu {
            ForEach(abschnitte, id: \.titel) { abschnitt in
                Section(abschnitt.titel) {
                    ForEach(abschnitt.knoepfe) { knopf in
                        Button {
                            gesendet = knopf
                            Task {
                                if await !conversation.botKnopfGetippt(knopf, in: message) { gesendet = nil }
                            }
                        } label: {
                            if let beschreibung = knopf.beschreibung {
                                Text(knopf.text) + Text("\n" + beschreibung)
                            } else {
                                Text(knopf.text)
                            }
                        }
                        .accessibilityIdentifier("botknopf.\(knopf.nummer)")
                    }
                }
            }
        } label: {
            Label((benutzt ?? gesendet)?.text ?? tastatur.titel ?? BotKnopfText.wert("botknopf.liste"),
                  systemImage: (benutzt ?? gesendet) == nil ? "list.bullet" : "checkmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.cyan)
                .padding(.horizontal, 8).padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bgElevated))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .disabled((benutzt ?? gesendet) != nil)
        .accessibilityIdentifier("botknopf.liste.menue")
    }

    private var abschnitte: [(titel: String, knoepfe: [BotKnopf])] {
        var ergebnis: [(titel: String, knoepfe: [BotKnopf])] = []
        for knopf in tastatur.knoepfe {
            let titel = knopf.abschnitt ?? ""
            if let i = ergebnis.firstIndex(where: { $0.titel == titel }) {
                ergebnis[i].knoepfe.append(knopf)
            } else {
                ergebnis.append((titel, [knopf]))
            }
        }
        return ergebnis
    }
}

// MARK: - Antworttastatur über dem Eingabefeld

/// The bot's reply keyboard (Telegram), above the composer while it is in force (`aktiveAntworttastatur`). A tap
/// sends the button's text, as in Telegram; a single-use keyboard disappears with that message.
public struct BotAntworttastatur: View {
    let conversation: ConversationModel

    public init(conversation: ConversationModel) {
        self.conversation = conversation
    }

    public var body: some View {
        if let aktiv = BotKnoepfe.aktiveAntworttastatur(conversation.botNachrichten) {
            VStack(spacing: 4) {
                ForEach(Array(aktiv.tastatur.reihen.enumerated()), id: \.offset) { _, reihe in
                    HStack(spacing: 4) {
                        ForEach(reihe) { knopf in
                            BotKnopfTaste(knopf: knopf, message: aktiv.nachricht, tastatur: aktiv.tastatur,
                                          conversation: conversation, benutzt: nil, kompakt: true)
                        }
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Theme.bgSurface)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(BotKnopfText.wert("botknopf.tastatur"))
            .accessibilityIdentifier("botknopf.antworttastatur")
        }
    }
}
