import MNCore
import MNMatrix
import SwiftUI

/// The one video surface of the chat: Mac bubble, phone bubble and album tile draw the same still in the same box.
///
/// The box is fixed before anything is loaded (`VideoVorschauRegel.masse`), so the row never jumps when the picture
/// appears or fails. The still is asked for only after the row stayed visible for `VideoVorschauRegel.sichtbarWartezeit`;
/// scrolling on cancels the waiting task and no film is fetched.
struct VideoVorschau<Meta: View>: View {
    let message: ChatMessage
    /// Fixed surface. The caller computes it once from the event's video info.
    let breite: CGFloat
    let hoehe: CGFloat
    var zeigtPlay = true
    var zeigtDauer = true
    var ecken: CGFloat = 12
    let laden: @MainActor () async -> Data?
    /// Changes when new media handles arrive. A remembered window keeps its rows, so the still has to be asked for
    /// again once the handle is there instead of keeping the first failure.
    var stand = 0
    @ViewBuilder let meta: () -> Meta

    @State private var bild: PlattformBild?
    @State private var fehler = false

    init(message: ChatMessage, breite: CGFloat, hoehe: CGFloat, zeigtPlay: Bool = true, zeigtDauer: Bool = true,
         ecken: CGFloat = 12, laden: @escaping @MainActor () async -> Data?, stand: Int = 0,
         @ViewBuilder meta: @escaping () -> Meta) {
        self.message = message
        self.breite = breite
        self.hoehe = hoehe
        self.zeigtPlay = zeigtPlay
        self.zeigtDauer = zeigtDauer
        self.ecken = ecken
        self.laden = laden
        self.stand = stand
        self.meta = meta
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: ecken).fill(Theme.bgElevated)
            if let bild {
                bildAnsicht(bild)
                    .resizable()
                    .scaledToFill()
                    .frame(width: breite, height: hoehe)
                    .clipped()
            } else if fehler {
                // The shared media placeholder of the attachment session is not on master yet: this simple state keeps
                // the same box and says honestly that no preview arrived.
                VStack(spacing: 5) {
                    Image(systemName: "film").font(.system(size: 20, weight: .semibold))
                    Text("Keine Vorschau").font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(Theme.textSecondary)
            } else {
                ProgressView().controlSize(.small).tint(Theme.cyan)
            }
            // A soft bottom shade keeps the play badge and the metadata readable over a bright frame.
            if zeigtPlay || zeigtDauer {
                LinearGradient(colors: [.clear, .black.opacity(0.42)],
                               startPoint: .center, endPoint: .bottom)
                    .allowsHitTesting(false)
            }
            if zeigtPlay {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: min(44, max(26, hoehe * 0.22))))
                    .foregroundStyle(.white, Theme.cyan)
                    .shadow(radius: 5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
            if zeigtDauer, let dauer = StatusDarstellung.dauer(message.videoDuration) {
                Text(dauer)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Capsule().fill(.black.opacity(0.6)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(6)
                    .allowsHitTesting(false)
            }
            // Time, „bearbeitet“ and the check marks stay inside the fixed surface, bottom right, so the bubble's
            // contour never cuts them off.
            meta()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(6)
        }
        .frame(width: breite, height: hoehe)
        .clipShape(RoundedRectangle(cornerRadius: ecken))
        .task(id: "\(message.id)-\(message.transactionID ?? "")-\(message.eventID ?? "")-\(message.sendState)-\(stand)") {
            // A row retries when its send state, its transaction id or its event id changes: the sender's own film
            // becomes reachable with the outbox link, and a sent event with its server media. `stand` counts new
            // media handles, so a remembered window asks for its still again once the handle arrives. The 1 s window
            // still stands in front of every attempt, so this is not a loop.
            let daten = await VideoVorschauRegel.nachSichtbarkeit { await laden() }
            guard !Task.isCancelled else { return }
            if let daten, let geladen = PlattformBild(data: daten) {
                bild = geladen
                fehler = false
            } else {
                fehler = true
            }
        }
    }

    @ViewBuilder private func bildAnsicht(_ image: PlattformBild) -> Image {
        #if os(macOS)
        Image(nsImage: image)
        #else
        Image(uiImage: image)
        #endif
    }
}

/// Time, „bearbeitet“ and the state marks over a video's still: white on a dark capsule, inside the fixed surface, so
/// the bubble's contour never cuts them. `SendeHaken` keeps its own state colours (read = cyan, failed = red).
struct VideoMetazeile: View {
    let message: ChatMessage

    var body: some View {
        HStack(spacing: 3) {
            if message.isEdited { Text("bearbeitet") }
            Text(message.anzeigezeit.formatted(date: .omitted, time: .shortened))
            if message.angezeigtEigen { SendeHaken(message: message) }
        }
        .font(.system(size: 9.5, weight: .medium))
        .foregroundStyle(.white)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 5).padding(.vertical, 2)
        .background(Capsule().fill(.black.opacity(0.45)))
        .accessibilityElement(children: .combine)
    }
}

extension VideoVorschau where Meta == EmptyView {
    init(message: ChatMessage, conversation: ConversationModel, breite: CGFloat, hoehe: CGFloat,
         zeigtPlay: Bool = true, zeigtDauer: Bool = true, ecken: CGFloat = 12) {
        self.init(message: message, breite: breite, hoehe: hoehe, zeigtPlay: zeigtPlay, zeigtDauer: zeigtDauer,
                  ecken: ecken,
                  laden: { await conversation.videoVorschauBild(fuer: message) },
                  stand: conversation.medienStand(fuer: message.id),
                  meta: { EmptyView() })
    }
}

extension VideoVorschau {
    init(message: ChatMessage, conversation: ConversationModel, breite: CGFloat, hoehe: CGFloat,
         zeigtPlay: Bool = true, zeigtDauer: Bool = true, ecken: CGFloat = 12,
         @ViewBuilder meta: @escaping () -> Meta) {
        self.init(message: message, breite: breite, hoehe: hoehe, zeigtPlay: zeigtPlay, zeigtDauer: zeigtDauer,
                  ecken: ecken,
                  laden: { await conversation.videoVorschauBild(fuer: message) },
                  stand: conversation.medienStand(fuer: message.id),
                  meta: meta)
    }
}
