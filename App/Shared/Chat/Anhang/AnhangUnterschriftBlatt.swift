import ImageIO
import MNCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Preview before anything leaves: every attachment with name, size, type and a remove button, one caption field,
/// Send and Cancel. Enter inserts a newline, Escape cancels; the field is prefilled with the composer draft so an already typed
/// text becomes the caption instead of being lost. The sheet releases its security scopes on every way out and
/// loads thumbnails off the main thread.
struct AnhangUnterschriftBlatt: View {
    @State private var aktuell: AnhangEntwurf
    @Binding var text: String
    let onSenden: (AnhangEntwurf, String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var captionFokus: Bool
    @State private var gesendet = false
    /// Layers per original, so a picture edited once can be edited again (#41).
    @State private var bearbeitungen: [URL: BildBearbeitung] = [:]
    @State private var editor: BildEditorAuftrag?
    /// Releases the draft when this sheet's state ends while the editor covers it (room switch, sign-out).
    @State private var wache = AnhangEntwurfWache()
    @AppStorage(SmileyWandler.einstellungSchluessel) private var smileysAn = true
    #if os(macOS)
    @State private var zeigtEmoji = false
    #endif

    init(entwurf: AnhangEntwurf, text: Binding<String>,
         onSenden: @escaping (AnhangEntwurf, String?) -> Void) {
        _aktuell = State(initialValue: entwurf)
        _text = text
        self.onSenden = onSenden
    }

    var body: some View {
        #if os(iOS)
        // iPhone: caption and buttons sit in the bottom inset, which the keyboard lifts; the title and the list
        // above them scroll and shrink into whatever height is left (#31). The system keeps the field on the keyboard.
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                titel
                liste
            }
            .padding([.horizontal, .top], 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                unterschriftZeile
                knoepfe
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(Theme.bgBase)
        }
        .background(Theme.bgBase)
        .onAppear(perform: erschienen)
        .onChange(of: aktuell.urls) { wache.offen = aktuell }
        .onDisappear(perform: verschwunden)
        .bildEditor($editor, onFertig: uebernimm)
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled()
        #else
        VStack(alignment: .leading, spacing: 12) {
            titel
            liste
            unterschriftZeile
            knoepfe
        }
        .padding(18)
        .frame(minWidth: 320, maxWidth: 440)
        .background(Theme.bgBase)
        .onAppear(perform: erschienen)
        .onChange(of: aktuell.urls) { wache.offen = aktuell }
        .onDisappear(perform: verschwunden)
        .bildEditor($editor, onFertig: uebernimm)
        #endif
    }

    private var titel: some View {
        Text(aktuell.urls.count > 1 ? "Anhänge senden" : "Anhang senden")
            .font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.textPrimary)
    }

    @ViewBuilder private var liste: some View {
        if aktuell.istLeer {
            Text("Kein Anhang ausgewählt.").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
        } else {
            #if os(iOS)
            // Already inside the sheet's scroll view.
            zeilen
            #else
            ScrollView { zeilen }.frame(maxHeight: 220)
            #endif
        }
    }

    private var zeilen: some View {
        VStack(spacing: 6) {
            ForEach(aktuell.urls, id: \.self) { url in
                zeile(url)
            }
        }
    }

    private var unterschriftZeile: some View {
        HStack(spacing: 6) {
            // Captions use the same multiline editing as chat messages.
            TextField("Bildunterschrift oder Nachricht …", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .focused($captionFokus)
                .lineLimit(1...5)
                .accessibilityIdentifier("anhang.unterschrift")
                .smileysUmwandeln($text, aktiv: smileysAn, feldFokussiert: captionFokus)
            #if os(macOS)
            // The iPhone keeps the system keyboard with its emoji key.
            Button { zeigtEmoji.toggle() } label: {
                Image(systemName: "face.smiling").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(.plain)
            .help("Emoji einfügen")
            .accessibilityLabel("Emoji")
            .accessibilityIdentifier("anhang.emoji")
            .popover(isPresented: $zeigtEmoji, arrowEdge: .bottom) {
                EmojiAuswahl(titel: "Emoji", breite: 320, hoehe: 390, kennung: "emoji") { symbol in
                    text += symbol
                    zeigtEmoji = false
                    captionFokus = true
                } onSchliessen: {
                    zeigtEmoji = false
                    captionFokus = true
                }
            }
            #endif
        }
    }

    private var knoepfe: some View {
        HStack {
            Spacer()
            Button("Abbrechen") {
                aktuell.freigeben()
                dismiss()
            }
            .buttonStyle(.bordered)
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("anhang.abbrechen")
            Button("Senden") { senden() }
                .buttonStyle(.plain)
                .padding(.horizontal, 16).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.cyan))
                .foregroundStyle(Theme.onAccent)
                .disabled(aktuell.istLeer)
                .accessibilityIdentifier("anhang.senden")
        }
    }

    private func erschienen() {
        captionFokus = true
        wache.offen = aktuell
    }

    /// After "Senden" the caller owns the files and releases them when the async upload has copied them.
    /// Any other disappearance (room switch, chat close, sign-out) releases here. The editor covering the sheet is
    /// not such a way out; if the sheet goes away under it, `wache` releases the draft.
    private func verschwunden() {
        if !gesendet, editor == nil { aktuell.freigeben() }
    }

    private func senden() {
        guard !aktuell.istLeer, !gesendet else { return }
        let caption = SmileyWandler.fuerSenden(text, aktiv: smileysAn)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        gesendet = true
        wache.offen = nil
        onSenden(aktuell, caption.isEmpty ? nil : caption)
        dismiss()
    }

    @ViewBuilder private func zeile(_ url: URL) -> some View {
        HStack(spacing: 8) {
            AnhangVorschauBild(url: url)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text(MedienName.sicher(url.lastPathComponent))
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                HStack(spacing: 4) {
                    if let typ = AnhangAnzeige.typName(mime: nil, name: url.lastPathComponent) {
                        Text(typ)
                    }
                    if let groesse = AnhangAnzeige.groesse(Self.groesse(url)) {
                        Text("· \(groesse)")
                    }
                    if aktuell.original(von: url) != nil {
                        Text("· bearbeitet").accessibilityIdentifier("anhang.bearbeitet")
                    }
                }
                .font(.system(size: 10.5)).foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 4)
            let original = aktuell.original(von: url) ?? url
            if BildBearbeitbar.ist(original) {
                let erstes = aktuell.urls.first { BildBearbeitbar.ist(aktuell.original(von: $0) ?? $0) }
                BildBearbeitenKnopf(kuerzel: url == erstes) {
                    editor = BildEditorAuftrag(aktuell: url, original: original,
                                               start: bearbeitungen[original] ?? BildBearbeitung())
                }
            }
            Button {
                aktuell.entferne(url)
            } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 15))
                    .foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Anhang entfernen")
            .accessibilityIdentifier("anhang.entfernen")
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bgSurface))
    }

    /// The edited copy takes the row's place; the original file is never written to.
    private func uebernimm(_ auftrag: BildEditorAuftrag, _ ergebnis: BildEditorErgebnis) {
        switch ergebnis {
        case .unveraendert: break
        case .original:
            aktuell.ersetze(auftrag.aktuell, durch: auftrag.original)
            bearbeitungen[auftrag.original] = nil
        case .bearbeitet(let url, let stand):
            aktuell.ersetze(auftrag.aktuell, durch: url)
            bearbeitungen[auftrag.original] = stand
        }
    }

    private static func groesse(_ url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
    }
}

/// Loads a small thumbnail once, off the main thread. The body no longer decodes a full image on every pass.
private struct AnhangVorschauBild: View {
    let url: URL
    @State private var bild: PlattformBild?

    var body: some View {
        Group {
            if let bild {
                bildAnsicht(bild).resizable().scaledToFill()
            } else {
                Image(systemName: AnhangAnzeige.symbol(mime: nil, name: url.lastPathComponent))
                    .font(.system(size: 20)).foregroundStyle(Theme.cyan)
            }
        }
        .frame(width: 44, height: 44)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.bgElevated))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: url) {
            bild = await Self.laden(url)
        }
    }

    private struct CGKasten: @unchecked Sendable {
        let cg: CGImage
    }

    private static func laden(_ url: URL) async -> PlattformBild? {
        let endung = url.pathExtension.lowercased()
        guard ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp"].contains(endung) else { return nil }
        let kasten = await Task.detached(priority: .utility) { () -> CGKasten? in
            guard let quelle = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(quelle, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceThumbnailMaxPixelSize: 128,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                  ] as CFDictionary) else { return nil }
            return CGKasten(cg: cg)
        }.value
        guard let cg = kasten?.cg else { return nil }
        #if os(macOS)
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        #else
        return UIImage(cgImage: cg)
        #endif
    }

    private func bildAnsicht(_ image: PlattformBild) -> Image {
        #if os(macOS)
        Image(nsImage: image)
        #else
        Image(uiImage: image)
        #endif
    }
}
