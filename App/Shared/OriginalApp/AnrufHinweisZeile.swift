import MNMatrix
import SwiftUI

/// The line under a bridge's call or huddle message: the bridge reports a call, the call itself happens in the
/// service's own app. Hidden when the message is no call event (`Anrufhinweis`) or the app is not installed.
struct AnrufHinweisZeile: View {
    let room: RoomSummary
    @State private var hinweis: String?

    /// Lab only: shows the line although the service's app is not installed on this machine.
    private var vorschau: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["MN_ANRUF_VORSCHAU"] == "1"
        #else
        false
        #endif
    }

    var body: some View {
        if let ziel = OriginalAppKatalog.ziel(netzwerk: room.network, kennung: room.appKennung,
                                              plattform: OriginalAppVerfuegbarkeit.plattform, aktion: .oeffnen,
                                              istGruppe: room.isGroup || room.isStatusFeed || room.isInvite),
           vorschau || OriginalAppVerfuegbarkeit.vorhanden(room.network) {
            VStack(alignment: .leading, spacing: 3) {
                Button {
                    OriginalAppVerfuegbarkeit.oeffnen(ziel.url) { erfolg in
                        hinweis = erfolg ? ziel.hinweis : "\(ziel.dienst) ließ sich nicht öffnen. Ist die App installiert?"
                    }
                } label: {
                    Label("In Original-App anrufen", systemImage: "phone.arrow.up.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.cyan)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Öffnet \(ziel.dienst). Der Anruf wird dort gestartet.")
                .accessibilityIdentifier("chat.anrufhinweis")
                if let hinweis {
                    Text(hinweis).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("chat.anrufhinweis.text")
                }
            }
            .padding(.horizontal, 12).padding(.top, 4)
        }
    }
}

extension View {
    /// Adds the call line below a message when a bridge wrote it as a call event. A normal message stays unchanged.
    @ViewBuilder
    func anrufHinweis(_ message: ChatMessage, room: RoomSummary?) -> some View {
        if let room, Anrufhinweis.ist(network: room.network, kind: message.kind, body: message.body,
                                      isOwn: message.isOwn) {
            VStack(alignment: .leading, spacing: 0) {
                self
                AnrufHinweisZeile(room: room)
            }
        } else {
            self
        }
    }
}
