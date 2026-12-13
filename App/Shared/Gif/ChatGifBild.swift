import AVFoundation
import MNCore
import MNMatrix
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// An image row that copes with media that is not ready yet.
///
/// 1. The static thumbnail paints first.
/// 2. If the thumbnail endpoint fails (a fresh upload, a bridge event without a usable thumbnail), the full media is
///    used for the still picture. That is the fallback that replaced the permanent „Bild nicht verfügbar“.
/// 3. A GIF animates only while the row is on screen and only with "Bewegung reduzieren" off.
///
/// The load task is keyed by event id, send state *and* the media handles: an own GIF starts as a local echo and
/// becomes a server event later, and a remembered window paints before the SDK delivered its media handle. Both
/// later states must try again instead of keeping the first failure.
struct ChatBildAnsicht: View {
    let message: ChatMessage
    let conversation: ConversationModel
    let maxSize: CGFloat
    let fallbackSize: CGSize
    let accessibilityLabel: String
    let onOpen: () -> Void

    @Environment(\.accessibilityReduceMotion) private var bewegungReduziert
    @Environment(\.zeitleisteRuht) private var ruht
    @State private var standbild: PlattformBild?
    @State private var animation: AnimiertesBild?
    @State private var fehler = false
    @State private var sichtbar = false
    @State private var neuversuch = MedienNeuversuch()

    var body: some View {
        Group {
            if let standbild {
                // Mac: a real Button keeps keyboard and VoiceOver activation. iPhone: a tap gesture, so the row's
                // long press (reactions) is not swallowed by a Button (Nachtrag 2, review P2).
                #if os(macOS)
                Button(action: onOpen) {
                    bildflaeche(standbild)
                }
                .buttonStyle(.plain)
                .help("Groß anzeigen")
                .accessibilityLabel(accessibilityLabel)
                .accessibilityIdentifier("message.image")
                #else
                bildflaeche(standbild)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onOpen)
                    .help("Groß anzeigen")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction(.default, onOpen)
                    .accessibilityLabel(accessibilityLabel)
                    .accessibilityIdentifier("message.image")
                #endif
            } else {
                // The same box and corners as the picture: loading, error and retry never move the row.
                MedienPlatzhalter(art: platzhalterArt, lage: fehler ? .fehler : .laedt,
                                  groesse: rahmen,
                                  aufErneutLaden: fehler ? { erneutLaden() } : nil)
                    .accessibilityIdentifier(fehler ? "message.image.fehler" : "message.image.laedt")
            }
        }
        .onAppear {
            sichtbar = true
            if animation == nil, message.animiert { starteAnimation() }
        }
        .onDisappear { sichtbar = false }
        .task(id: "\(message.id)-\(message.sendState)-\(conversation.medienStand(fuer: message.id))-\(neuversuch.kennung)") { await ladeStandbild() }
    }

    @ViewBuilder
    private func bildflaeche(_ standbild: PlattformBild) -> some View {
        ZStack {
            if let animation, sichtbar, !ruht, !bewegungReduziert {
                AnimiertesBildFlaeche(bild: animation, spielt: true)
            } else {
                bildAnsicht(standbild).resizable().scaledToFit()
            }
        }
        .frame(width: rahmen.width, height: rahmen.height)
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .contentShape(Rectangle())
    }

    /// Same box before and after the picture arrives; otherwise the row grows and the text moves under the reader.
    private var rahmen: CGSize {
        guard let groesse = message.bildGroesse, groesse.width > 0, groesse.height > 0 else { return fallbackSize }
        let skala = min(1, maxSize / max(groesse.width, groesse.height))
        return CGSize(width: (groesse.width * skala).rounded(), height: (groesse.height * skala).rounded())
    }

    private var cacheSchluessel: String { "\(conversation.roomID)/\(message.id)" }

    private var platzhalterArt: MedienPlatzhalter.Art {
        if case .sticker = message.kind { return .sticker }
        return message.animiert ? .gif : .bild
    }

    /// "Erneut laden": a new attempt, and the task id changes so the load really runs again.
    private func erneutLaden() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MN_DEBUG_MEDIEN"] == "1" {
            print("medien.erneutLaden zeile=\(message.id) versuch=\(neuversuch.kennung + 1)")
        }
        #endif
        fehler = false
        neuversuch.erneut()
    }

    private func ladeStandbild() async {
        fehler = false
        if let daten = await conversation.thumbnail(for: message.id), let bild = PlattformBild(data: daten) {
            standbild = bild
            if message.animiert, sichtbar, animation == nil { starteAnimation() }
            return
        }
        // The thumbnail is missing or not ready: the animated file is still the picture itself. This also gives a GIF
        // its first frame before the decoder runs, and it is what makes a fresh own upload visible at once.
        if message.animiert, let datei = await conversation.animierteDatei(fuer: message) {
            let daten = await Self.daten(von: datei)
            if let daten, let bild = PlattformBild(data: daten) {
                standbild = bild
                animation = await AnimiertesBildCache.shared.bild(schluessel: cacheSchluessel, daten: daten)
                return
            }
        }
        fehler = true
    }

    /// Reads at most `AnimierteGrenze.maxBytes`; an unknown size is not read. The static thumbnail stays.
    private static func daten(von datei: URL) async -> Data? {
        let groesse = (try? datei.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        guard let groesse, groesse <= Int64(AnimierteGrenze.maxBytes) else { return nil }
        return await Task.detached(priority: .userInitiated) { try? Data(contentsOf: datei) }.value
    }

    private func starteAnimation() {
        guard message.animiert, !bewegungReduziert, animation == nil else { return }
        Task {
            guard let datei = await conversation.animierteDatei(fuer: message) else { return }
            let daten = await Self.daten(von: datei)
            guard let daten, let geladen = await AnimiertesBildCache.shared.bild(schluessel: cacheSchluessel, daten: daten) else { return }
            animation = geladen
            if standbild == nil { standbild = geladen.standbild }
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

/// A GIF that arrives as a video (WhatsApp sends its GIFs as `m.video` with `fi.mau.gif`). It loops silently in the
/// row and only runs while visible; tapping opens the shared media viewer.
struct ChatGifVideo: View {
    let message: ChatMessage
    let conversation: ConversationModel
    let maxSize: CGFloat
    let accessibilityLabel: String
    let onOpen: () -> Void

    @Environment(\.zeitleisteRuht) private var ruht
    @State private var spieler: GifSpieler?
    @State private var sichtbar = false
    @State private var fehler = false
    @State private var neuversuch = MedienNeuversuch()

    private var rahmen: CGSize {
        guard let groesse = message.bildGroesse, groesse.width > 0, groesse.height > 0 else {
            return CGSize(width: 240, height: 160)
        }
        let skala = min(1, maxSize / max(groesse.width, groesse.height))
        return CGSize(width: (groesse.width * skala).rounded(), height: (groesse.height * skala).rounded())
    }

    var body: some View {
        // Mac: a Button keeps keyboard activation. iPhone: a tap gesture, so the row's long press stays reachable.
        Group {
            #if os(macOS)
            Button(action: onOpen) { flaeche }
                .buttonStyle(.plain)
                .help("Groß anzeigen")
                .accessibilityLabel(accessibilityLabel)
                .accessibilityIdentifier("message.gifvideo")
            #else
            flaeche
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)
                .help("Groß anzeigen")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(.default, onOpen)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityIdentifier("message.gifvideo")
            #endif
        }
        .task(id: neuversuch.kennung) {
            if spieler == nil { lade() }
        }
        .onAppear {
            sichtbar = true
            spieler?.setzeSpielen(!ruht)
        }
        .onDisappear {
            sichtbar = false
            spieler?.setzeSpielen(false)
        }
        .onChange(of: ruht) { spieler?.setzeSpielen(sichtbar && !ruht) }
        // A remembered window paints before the media handle arrives; retry the failed load once it is there.
        .task(id: "\(message.id)-\(conversation.medienStand(fuer: message.id))") {
            if fehler, spieler == nil { lade() }
        }
    }

    @ViewBuilder
    private var flaeche: some View {
        ZStack {
            if let spieler {
                SpielerFlaeche(player: spieler.player)
            } else {
                MedienPlatzhalter(art: .gif, lage: fehler ? .fehler : .laedt, groesse: rahmen,
                                  aufErneutLaden: fehler ? { erneutLaden() } : nil)
            }
        }
        .frame(width: rahmen.width, height: rahmen.height)
        .background(Theme.bgElevated)
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .contentShape(Rectangle())
    }

    /// "Erneut laden" starts a new attempt; the task is keyed on the attempt so it runs again.
    private func erneutLaden() {
        fehler = false
        spieler = nil
        neuversuch.erneut()
    }

    private func lade() {
        Task {
            guard let datei = await conversation.animierteDatei(fuer: message) else { fehler = true; return }
            let spieler = await Task { @MainActor in GifSpieler(url: datei) }.value
            guard spieler != nil else { fehler = true; return }
            self.spieler = spieler
            spieler?.setzeSpielen(sichtbar && !ruht)
        }
    }
}

/// Looping, muted playback. A GIF never needs an audio session, so the video starts silently without touching the
/// system's playback settings (a running voice note is not interrupted).
@MainActor
final class GifSpieler {
    let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?

    init?(url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        player.isMuted = true
        player.actionAtItemEnd = .advance
        let item = AVPlayerItem(url: url)
        looper = AVPlayerLooper(player: player, templateItem: item)
    }

    func setzeSpielen(_ an: Bool) {
        if an { player.play() } else { player.pause() }
    }

    deinit { player.pause() }
}

#if os(macOS)
private struct SpielerFlaeche: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> SpielerView {
        let view = SpielerView()
        view.spielerEbene.player = player
        return view
    }

    func updateNSView(_ view: SpielerView, context: Context) {
        if view.spielerEbene.player !== player { view.spielerEbene.player = player }
    }
}

private final class SpielerView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var spielerEbene: AVPlayerLayer { layer as! AVPlayerLayer }

    override func makeBackingLayer() -> CALayer {
        let ebene = AVPlayerLayer()
        ebene.videoGravity = .resizeAspectFill
        return ebene
    }
}
#else
private struct SpielerFlaeche: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> SpielerUIView {
        let view = SpielerUIView()
        view.spielerEbene.player = player
        return view
    }

    func updateUIView(_ view: SpielerUIView, context: Context) {
        if view.spielerEbene.player !== player { view.spielerEbene.player = player }
    }
}

private final class SpielerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var spielerEbene: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        spielerEbene.videoGravity = .resizeAspectFill
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
#endif

extension EnvironmentValues {
    /// The timeline waits hidden behind the open chat as a warm chat (`WarmeChats`): its GIFs and typing dots stand
    /// still, so a hidden chat spends nothing on animation.
    @Entry var zeitleisteRuht = false
}
