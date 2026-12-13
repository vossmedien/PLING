import MNCore
import MNMatrix
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// An edited copy on its way into a chat's attachment preview. Nothing is sent from here: the chat that owns the
/// room takes the copy and shows the same preview as for every other attachment.
@MainActor @Observable
final class BildKopieUebergabe {
    static let shared = BildKopieUebergabe()

    struct Posten: Equatable {
        let raum: String
        let url: URL
        let seit = Date()
        /// `ruhe` when the copy was handed over or when the chat last closed something for it.
        var ruhe: Int
    }

    /// Counts presentations (viewer, gallery) that have finished closing. A sheet presented while another one is
    /// still closing is dropped, so the chat shows its preview only after such an end.
    private(set) var ruhe = 0

    func praesentationZu() { ruhe += 1 }

    /// The chat closed one more presentation for this copy and waits for its end.
    func wartetErneut() { wartend?.ruhe = ruhe }

    /// A copy whose chat never opened must not surface in it much later.
    private static let frist: TimeInterval = 20

    private(set) var wartend: Posten?

    /// A copy that was never taken is deleted when the next one arrives.
    func uebergib(_ url: URL, an raum: String) {
        if let alt = wartend, alt.url != url { BildExport.entfernen(alt.url) }
        wartend = Posten(raum: raum, url: url, ruhe: ruhe)
    }

    func nimm(fuer raum: String) -> URL? {
        guard let posten = wartend, posten.raum == raum else { return nil }
        wartend = nil
        guard Date().timeIntervalSince(posten.seit) < Self.frist else {
            BildExport.entfernen(posten.url)
            return nil
        }
        return posten.url
    }
}

extension View {
    /// The chat's side of the hand-over: takes a waiting copy for its room once the viewer above it has closed.
    /// `verdeckt` says whether the chat still shows something above itself (its gallery) and `raeumeWeg` closes it.
    /// The preview appears when the viewer, and then that presentation, report their end with `praesentationZu`.
    func bildKopieAnnahme(raum: String, verdeckt: @escaping () -> Bool = { false },
                          raeumeWeg: @escaping () -> Void = {}, uebernimm: @escaping (URL) -> Void) -> some View {
        let uebergabe = BildKopieUebergabe.shared
        let posten = uebergabe.wartend.flatMap { $0.raum == raum ? $0 : nil }
        return task(id: posten.map { "\($0.url.path) \($0.ruhe) \(uebergabe.ruhe)" }) {
            guard let posten = uebergabe.wartend, posten.raum == raum else { return }
            if posten.ruhe == uebergabe.ruhe {
                // Nothing has reported its end yet. The end restarts this task; the wait only covers a
                // presentation that never reports one.
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
            }
            if verdeckt() {
                raeumeWeg()
                uebergabe.wartetErneut()
                return
            }
            guard let url = uebergabe.nimm(fuer: raum) else { return }
            uebernimm(url)
        }
    }
}

/// The editor as the viewer opens it: the result is a copy, and „Fertig“ leads to the copy sheet above the editor,
/// so „Weiter bearbeiten“ returns to the same layers and history.
struct BildKopieEditor: View {
    let original: URL
    /// The chat the viewer belongs to; nil without one (lab, gallery outside a chat).
    let raum: String?
    /// true when the copy was handed to a chat: the viewer closes as well.
    let schliessen: (_ uebergeben: Bool) -> Void

    private struct Kopie: Identifiable {
        let id = UUID()
        let url: URL
    }

    @State private var kopie: Kopie?
    @State private var offen: URL?

    var body: some View {
        BildEditorBlatt(url: original, originalname: original.lastPathComponent, kopieHinweis: true) { ergebnis in
            if case .bearbeitet(let url, _) = ergebnis {
                offen = url
                kopie = Kopie(url: url)
            } else {
                schliessen(false)
            }
        } onAbbrechen: {
            schliessen(false)
        }
        // Every way out of the copy sheet that did not hand the copy on deletes it.
        .sheet(item: $kopie, onDismiss: verwirf) { eintrag in
            BildKopieBlatt(url: eintrag.url, raum: raum) { ziel in
                offen = nil
                kopie = nil
                BildKopieUebergabe.shared.uebergib(eintrag.url, an: ziel)
                schliessen(true)
            } onWeiter: {
                kopie = nil
            } onVerwerfen: {
                kopie = nil
                verwirf()
                schliessen(false)
            }
        }
    }

    private func verwirf() {
        if let offen { BildExport.entfernen(offen) }
        offen = nil
    }
}

/// What happens with a finished copy: into this chat, into another chat, out of the app, back to the editor or away.
struct BildKopieBlatt: View {
    let url: URL
    let raum: String?
    /// Hands the copy to the attachment preview of a room.
    let onSenden: (String) -> Void
    let onWeiter: () -> Void
    let onVerwerfen: () -> Void

    #if os(macOS)
    @Environment(AppModel.self) private var app: AppModel?
    private var inbox: InboxModel? { app?.inbox }
    #else
    @Environment(InboxModel.self) private var inbox: InboxModel?
    #endif
    @State private var waehltChat = false
    @State private var suche = ""
    @State private var sicherFehler = false

    private var raeume: [RoomSummary] {
        let alle = (inbox?.rooms ?? []).filter { !$0.isInvite && $0.id != raum }
        guard !suche.isEmpty else { return Array(alle.prefix(60)) }
        return alle.filter { $0.name.localizedCaseInsensitiveContains(suche) }
    }

    var body: some View {
        Group {
            if waehltChat { chatwahl } else { aktionen }
        }
        .padding(18)
        .background(Theme.bgBase)
        #if os(macOS)
        .frame(width: 400)
        .frame(minHeight: waehltChat ? 460 : nil)
        #else
        .presentationDetents([.medium, .large])
        #endif
        .accessibilityIdentifier("bildkopie")
    }

    private var aktionen: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Bearbeitete Kopie").font(.headline).foregroundStyle(Theme.textPrimary)
            Text("Das Original im Chat bleibt unverändert. Die Kopie enthält keine Aufnahmedaten wie Ort oder Kamera.")
                .font(.footnote).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            BildKopieVorschau(url: url)
                .frame(maxWidth: .infinity).frame(height: 170)
            VStack(spacing: 8) {
                if let raum {
                    zeile("In diesen Chat senden", "paperplane.fill", kennung: "bildkopie.senden", betont: true) {
                        onSenden(raum)
                    }
                }
                if inbox != nil {
                    zeile("Weiterleiten an …", "arrowshape.turn.up.right", kennung: "bildkopie.weiterleiten") {
                        waehltChat = true
                    }
                }
                #if os(macOS)
                ShareLink(item: url) { etikett("Teilen …", "square.and.arrow.up", betont: false) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("bildkopie.teilen")
                zeile("Sichern …", "arrow.down.circle", kennung: "bildkopie.sichern", aktion: sichern)
                #else
                ShareLink(item: url) { etikett("Teilen oder sichern", "square.and.arrow.up", betont: false) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("bildkopie.teilen")
                #endif
            }
            HStack {
                Button("Verwerfen", role: .destructive, action: onVerwerfen)
                    .accessibilityIdentifier("bildkopie.verwerfen")
                Spacer()
                Button("Weiter bearbeiten", action: onWeiter)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("bildkopie.weiter")
            }
            .frame(minHeight: 44)
        }
        .alert("Sichern fehlgeschlagen", isPresented: $sicherFehler) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Die Kopie konnte nicht gesichert werden.")
        }
    }

    private var chatwahl: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Weiterleiten an").font(.headline).foregroundStyle(Theme.textPrimary)
                Spacer()
                Button("Zurück") { waehltChat = false }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("bildkopie.chatwahl.zurueck")
            }
            Text("Im gewählten Chat öffnet sich die Anhang-Vorschau. Gesendet wird erst dort.")
                .font(.footnote).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Chat suchen", text: $suche).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("bildkopie.chatwahl.suche")
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(raeume) { ziel in
                        Button { weiterleiten(ziel.id) } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(ziel.displayName).font(.body.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                                Text(ziel.network.displayName).font(.caption).foregroundStyle(Theme.textSecondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    /// Opens the target chat the way a notification does; its composer then takes the copy into its preview.
    private func weiterleiten(_ ziel: String) {
        onSenden(ziel)
        #if os(macOS)
        inbox?.selectRoom(id: ziel)
        #else
        inbox?.open(NotificationOpening(roomID: ziel, eventID: nil))
        #endif
    }

    private func zeile(_ titel: String, _ symbol: String, kennung: String, betont: Bool = false,
                       aktion: @escaping () -> Void) -> some View {
        Button(action: aktion) { etikett(titel, symbol, betont: betont) }
            .buttonStyle(.plain)
            .accessibilityIdentifier(kennung)
    }

    private func etikett(_ titel: String, _ symbol: String, betont: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 22)
            Text(titel).font(.body.weight(betont ? .bold : .regular))
            Spacer()
        }
        .foregroundStyle(betont ? Theme.onAccent : Theme.textPrimary)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(RoundedRectangle(cornerRadius: 10).fill(betont ? Theme.cyan : Theme.bgSurface))
        .contentShape(Rectangle())
    }

    #if os(macOS)
    private func sichern() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let ziel = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: ziel.path) { try FileManager.default.removeItem(at: ziel) }
            try FileManager.default.copyItem(at: url, to: ziel)
        } catch {
            sicherFehler = true
        }
    }
    #endif
}

/// The finished copy, decoded off the main thread.
private struct BildKopieVorschau: View {
    let url: URL
    @State private var bild: CGImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(Theme.bgSurface)
            if let bild {
                Image(decorative: bild, scale: 1).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .padding(6)
            } else {
                ProgressView()
            }
        }
        .accessibilityLabel("Vorschau der bearbeiteten Kopie")
        .task(id: url) {
            let url = url
            bild = await Task.detached(priority: .userInitiated) { BildExport.laden(url, maxKante: 800) }.value
        }
    }
}
