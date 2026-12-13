import MNCore
import MNMatrix
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The picture grid of an album bubble. It never draws the reaction chrome over a tile: a tile is one button for the
/// viewer, and a long press/right click opens the per-picture menu.
///
/// The frames come from `AlbumRasterLayout`, the same pure function both apps use; the grid therefore hugs its
/// bubble instead of growing into the chat column, and every tile is filled and cropped (no letterbox).
struct AlbumRaster: View {
    let nachrichten: [ChatMessage]
    let maxWidth: CGFloat
    let bildLaden: @MainActor (String) async -> Data?
    /// A video tile's still. It follows the same visibility rule as a chat row, so an album scroll never fetches films.
    let videoBildLaden: @MainActor (ChatMessage) async -> Data?
    /// Per message: how often a media handle newly arrived for that row. A remembered window keeps its rows, so the
    /// tile load must be able to start again once the handle is there - only for the row it concerns, so a running
    /// film download of another tile is not restarted.
    let medienStand: @MainActor (String) -> Int
    let kannLoeschen: @MainActor (ChatMessage) -> Bool
    let onOpen: (ChatMessage) -> Void
    let onReaktion: (ChatMessage, String) -> Void
    let onLoeschen: (ChatMessage) -> Void
    /// Opens the full emoji selection; without it the tile menu offers only the six quick reactions.
    var onAlle: (() -> Void)?

    init(nachrichten: [ChatMessage], conversation: ConversationModel, maxWidth: CGFloat,
         onOpen: @escaping (ChatMessage) -> Void,
         onReaktion: @escaping (ChatMessage, String) -> Void,
         onLoeschen: @escaping (ChatMessage) -> Void,
         onAlle: (() -> Void)? = nil) {
        self.init(nachrichten: nachrichten, maxWidth: maxWidth,
                  bildLaden: { await conversation.thumbnail(for: $0) },
                  videoBildLaden: { await conversation.videoVorschauBild(fuer: $0) },
                  medienStand: { conversation.medienStand(fuer: $0) },
                  kannLoeschen: { conversation.kannLoeschen($0) },
                  onOpen: onOpen, onReaktion: onReaktion, onLoeschen: onLoeschen)
        self.onAlle = onAlle
    }

    init(nachrichten: [ChatMessage], maxWidth: CGFloat,
         bildLaden: @escaping @MainActor (String) async -> Data?,
         videoBildLaden: @escaping @MainActor (ChatMessage) async -> Data? = { _ in nil },
         medienStand: @escaping @MainActor (String) -> Int = { _ in 0 },
         kannLoeschen: @escaping @MainActor (ChatMessage) -> Bool,
         onOpen: @escaping (ChatMessage) -> Void,
         onReaktion: @escaping (ChatMessage, String) -> Void,
         onLoeschen: @escaping (ChatMessage) -> Void) {
        self.nachrichten = nachrichten
        self.maxWidth = maxWidth
        self.bildLaden = bildLaden
        self.videoBildLaden = videoBildLaden
        self.medienStand = medienStand
        self.kannLoeschen = kannLoeschen
        self.onOpen = onOpen
        self.onReaktion = onReaktion
        self.onLoeschen = onLoeschen
    }

    private var layout: AlbumRasterLayout {
        AlbumRasterLayout.layout(anzahl: nachrichten.count, breite: maxWidth)
    }

    var body: some View {
        let layout = layout
        ZStack(alignment: .topLeading) {
            ForEach(Array(layout.kacheln.enumerated()), id: \.offset) { index, rasterKachel in
                kachel(index, rahmen: rasterKachel.rahmen, mehr: rasterKachel.mehr)
                    .frame(width: rasterKachel.rahmen.width, height: rasterKachel.rahmen.height)
                    .offset(x: rasterKachel.rahmen.minX, y: rasterKachel.rahmen.minY)
            }
        }
        .frame(width: layout.breite, height: layout.hoehe, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("album.raster")
    }

    private func kachel(_ index: Int, rahmen: CGRect, mehr: Int?) -> some View {
        let message = nachrichten[index]
        let letzte = index == layout.sichtbar - 1
        return Button { onOpen(message) } label: {
            ZStack(alignment: .bottomTrailing) {
                AlbumKachelBild(message: message, groesse: rahmen.size, bildLaden: bildLaden,
                                videoBildLaden: videoBildLaden, medienStand: medienStand)
                if istVideo(message) {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(.white, Theme.cyan)
                        .shadow(radius: 4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let mehr {
                    Color.black.opacity(0.58)
                    Text("+\(mehr)")
                        .font(.system(size: 26, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .shadow(color: Theme.magenta, radius: 0, x: -2, y: 0)
                        .shadow(color: Theme.cyan, radius: 0, x: 2, y: 0)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("album.mehr")
                }
                if letzte {
                    timeUndStatus(message)
                }
            }
            .frame(width: rahmen.width, height: rahmen.height)
            .clipped()
        }
        .buttonStyle(.plain)
        .contextMenu {
            Menu("Reagieren") {
                ForEach(["👍", "❤️", "😂", "😮", "😢", "🙏"], id: \.self) { emoji in
                    Button(emoji) { onReaktion(message, emoji) }
                }
                if let onAlle {
                    Button("Alle Emojis …", systemImage: "face.smiling") { onAlle() }
                }
            }
            if kannLoeschen(message) {
                Button("Für alle löschen", role: .destructive) { onLoeschen(message) }
            }
        }
        .accessibilityLabel("Bild \(index + 1) von \(nachrichten.count)")
        .accessibilityIdentifier("album.kachel.\(message.id)")
    }

    private func timeUndStatus(_ message: ChatMessage) -> some View {
        HStack(spacing: 3) {
            Text(message.anzeigezeit.formatted(date: .omitted, time: .shortened))
            if message.angezeigtEigen {
                Image(systemName: statusSymbol(message.sendState))
            }
        }
        .font(.system(size: 9.5, weight: .medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 5).padding(.vertical, 2)
        .background(Capsule().fill(.black.opacity(0.45)))
        .padding(4)
    }

    private func statusSymbol(_ state: SendState) -> String {
        switch state {
        case .sent: "checkmark"
        case .sending: "clock"
        case .failed: "exclamationmark.circle"
        }
    }

    private func istVideo(_ message: ChatMessage) -> Bool {
        if case .video = message.kind { return true }
        return false
    }
}

private struct AlbumKachelBild: View {
    let message: ChatMessage
    let groesse: CGSize
    let bildLaden: (String) async -> Data?
    let videoBildLaden: (ChatMessage) async -> Data?
    let medienStand: @MainActor (String) -> Int
    @State private var bild: PlattformBild?
    @State private var fehler = false

    private var istVideo: Bool {
        if case .video = message.kind { return true }
        return false
    }

    var body: some View {
        Group {
            if istVideo {
                // A video tile is the same still as the chat row, in the tile's own frame and without a second play
                // badge (the album grid draws it itself).
                VideoVorschau(message: message, breite: groesse.width, hoehe: groesse.height,
                              zeigtPlay: false, zeigtDauer: false, ecken: 0,
                              laden: { await videoBildLaden(message) }, stand: medienStand(message.id),
                              meta: { EmptyView() })
            } else {
                if let bild {
                    // The loaded thumbnail fills the tile; the shared placeholder only covers loading and failure, so a
                    // grid never replaces pictures with glyphs. Tapping the tile opens the viewer, the retry path.
                    bildAnsicht(bild)
                        .resizable()
                        .scaledToFill()
                } else {
                    MedienPlatzhalter(art: .bild, lage: fehler ? .fehler : .laedt, groesse: groesse, kompakt: true)
                }
            }
        }
        .frame(width: groesse.width, height: groesse.height)
        .clipped()
        .task(id: "\(message.id)-\(medienStand(message.id))") {
            // A newly arrived media handle (`medienStand`) restarts the load; only a failed load shows the retry state.
            guard !istVideo else { return }
            fehler = false
            guard let data = await bildLaden(message.id), let geladen = PlattformBild(data: data) else {
                bild = nil
                fehler = true
                return
            }
            bild = geladen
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
