import MNCore
import MNMatrix
import SwiftUI
import UIKit

/// Non-observable bridge between composer and timeline for the send-arrival animation flag: written when a message
/// leaves the composer and read only in `onChange` when the new row arrives — never triggers a view-body pass.
final class PhoneChatBruecke {
    var sendeErwartet = false
}

/// Holds bubble sizes (from `.onGeometryChange(for: CGSize.self)`, which does not fire while scrolling) and weak
/// `UIView` anchors so global window frames are queried on demand only when the long-press overlay opens.
final class BlasenAnkerSpeicher {
    private final class SchwacheAnsicht {
        weak var view: UIView?
        init(_ view: UIView) { self.view = view }
    }

    var groessen: [String: CGSize] = [:]
    private var ansichten: [String: SchwacheAnsicht] = [:]

    func setze(_ view: UIView, fuer id: String) {
        ansichten[id] = SchwacheAnsicht(view)
    }

    func entferne(_ view: UIView, fuer id: String) {
        if ansichten[id]?.view === view || ansichten[id]?.view == nil {
            ansichten.removeValue(forKey: id)
        }
    }

    func globalRahmen(fuer id: String) -> CGRect? {
        guard let view = ansichten[id]?.view, view.window != nil else { return nil }
        return view.convert(view.bounds, to: nil)
    }
}

/// Non-interactive anchor behind each bubble so `BlasenAnkerSpeicher.globalRahmen(fuer:)` can compute window
/// coordinates on demand at long-press time with zero work during scrolling.
struct BlasenAnker: UIViewRepresentable {
    let id: String
    let speicher: BlasenAnkerSpeicher

    final class Coordinator {
        var letzteID: String?
        weak var speicher: BlasenAnkerSpeicher?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.isOpaque = false
        view.isAccessibilityElement = false
        context.coordinator.letzteID = id
        context.coordinator.speicher = speicher
        speicher.setze(view, fuer: id)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if let alt = context.coordinator.letzteID, alt != id {
            context.coordinator.speicher?.entferne(uiView, fuer: alt)
        }
        context.coordinator.letzteID = id
        context.coordinator.speicher = speicher
        speicher.setze(uiView, fuer: id)
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        if let id = coordinator.letzteID {
            coordinator.speicher?.entferne(uiView, fuer: id)
        }
    }
}

/// Isolated iPad pointer reaction bar so `conversation.zeilenauswahl` never re-evaluates the surrounding timeline.
struct PhoneHoverLeiste: View {
    let zeileID: String
    let message: ChatMessage
    let conversation: ConversationModel
    let blasenAnker: BlasenAnkerSpeicher?
    let reaktionsregel: (ChatMessage) -> Reaktionsregel
    let onReagiere: (String) -> Void
    let onAlle: () -> Void

    var body: some View {
        if conversation.zeilenauswahl.aktiv == zeileID {
            let lage = blasenAnker.map { Leistenlage.lage(bubbleHoehe: $0.groessen[message.id]?.height ?? 0) }
            HoverLeisteHalter(zeile: zeileID, conversation: conversation) {
                Reaktionsleiste(message: message, regel: reaktionsregel(message), kompakt: true,
                                onWaehlen: onReagiere, onAlle: onAlle)
                    .padding(.top, lage == nil || lage == .innen ? 2 : 0)
                    .offset(y: lage == .oben ? -Leistenlage.anhebung : 0)
            }
        }
    }
}

/// The bubble of one message: quote, content, time and send state. The row and the long-press overlay draw the
/// same view, so the highlighted copy looks exactly like the message in the chat.
struct PhoneNachrichtBlase: View {
    let message: ChatMessage
    let gruppe: Nachrichtengruppe
    let conversation: ConversationModel
    var animiert = false
    var ankunft = false

    static func isMedia(_ message: ChatMessage) -> Bool {
        switch message.kind { case .image, .sticker: true; default: false }
    }

    private static func istVideoBlase(_ message: ChatMessage) -> Bool {
        if case .video = message.kind { return !message.istGifVideo }
        return false
    }

    var body: some View {
        let media = Self.isMedia(message)
        let nurEmoji = Nachrichtenart.nurEmoji(message.body)
        VStack(alignment: .leading, spacing: 4) {
            if let absender = message.weitergeleitetVon {
                WeiterleitungKopfzeile(absender: absender, eigen: message.angezeigtEigen, telefon: true)
            }
            if let reply = message.replyPreview {
                Text(reply).font(.caption).foregroundStyle(message.angezeigtEigen ? Theme.metaOwn : Theme.textSecondary).lineLimit(2)
                    .padding(.leading, 6).overlay(alignment: .leading) { Rectangle().fill(Theme.cyan).frame(width: 2) }
            }
            PhoneMessageContent(message: message, conversation: conversation, animiert: animiert)
            BotKnopfLeiste(message: message, conversation: conversation)
            // A film carries time and state inside its own surface (or, when very narrow, right below it);
            // repeating them here would double the line and widen the bubble past the video.
            if !Self.istVideoBlase(message) {
                HStack(spacing: 3) {
                    if message.isEdited { Text("bearbeitet") }
                    Text(message.anzeigezeit.formatted(date: .omitted, time: .shortened))
                    if message.angezeigtEigen { SendeHaken(message: message) }
                }
                .font(.caption2).foregroundStyle(message.angezeigtEigen ? Theme.metaOwn : Theme.textSecondary)
            }
            if message.isOwn, message.sendState == .failed {
                HStack(spacing: 14) {
                    Text("Nicht gesendet")
                    Button("Erneut senden") { Task { await conversation.erneutSenden(message) } }
                    Button("Verwerfen") { Task { await conversation.sendeverwerfen(message) } }
                }
                .font(.caption2.bold())
                .foregroundStyle(Theme.cyan)
                .accessibilityIdentifier("message.retry")
            }
        }
        .padding(.horizontal, media || nurEmoji ? 4 : 12)
        .padding(.vertical, media || nurEmoji ? 4 : 8)
        .background(GlitchBlasenHintergrund(id: message.id, eigen: message.angezeigtEigen, ankunft: ankunft,
                                            ausblenden: media || nurEmoji,
                                            raumID: conversation.roomID, absenderID: message.senderID,
                                            spitze: gruppe.endet, nurRahmen: media,
                                            ohneBlase: nurEmoji))
    }
}

/// An attachment that is still uploading or failed. It sits at the end of the chat like a sent message, so it is
/// visible from the first moment; a failure keeps its row with „Erneut senden“.
struct PhoneSendeZeile: View {
    let eintrag: Sendeausgang.Eintrag
    let conversation: ConversationModel

    var body: some View {
        let symbol: String = switch eintrag.art {
        case .bild: "photo"
        case .video: "video"
        case .sprache: "waveform"
        case .datei: "doc"
        }
        VStack(alignment: .trailing, spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.caption)
                Text(eintrag.dateiName).font(.subheadline).lineLimit(1)
                switch eintrag.zustand {
                case .bereit, .laeuft, .eingereiht:
                    ProgressView().controlSize(.mini).tint(Theme.metaOwn)
                case .fehler:
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.error)
                }
            }
            if let text = eintrag.meldung {
                Text(text).font(.caption2).foregroundStyle(Theme.error)
                    .multilineTextAlignment(.trailing)
                HStack(spacing: 14) {
                    Button("Erneut senden") { Task { await conversation.erneutSenden(eintrag.id) } }
                        .accessibilityIdentifier("sende.erneut")
                    Button("Verwerfen") { conversation.sendeEintragVerwerfen(eintrag.id) }
                        .foregroundStyle(Theme.textSecondary)
                }
                .font(.caption.bold())
            } else {
                Text("Wird gesendet …").font(.caption2).foregroundStyle(Theme.metaOwn)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(GlitchBlasenHintergrund(id: "sende-\(eintrag.id.uuidString)", eigen: true, ausblenden: true))
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sende.eintrag")
        .accessibilityValue(eintrag.meldung ?? "wird gesendet")
    }
}
