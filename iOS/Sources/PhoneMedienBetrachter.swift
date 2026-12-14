import AVKit
import MNCore
import MNMatrix
import QuickLook
import SwiftUI
import UIKit

/// Opens every attachment of a chat through one route. The selection lives at the screen, not in a chat row:
/// rows come and go with the timeline, and a viewer hanging on a row could not be closed once the row left.
@MainActor @Observable
final class PhoneMedienOeffner {
    let auswahl = MedienAuswahl()
    /// Only while the list really scrolls; a deliberate tap right after it still opens the row.
    @ObservationIgnored private var inBewegung = false

    func oeffnen(_ posten: [MedienPosten], bei id: String) {
        guard !inBewegung else { return }
        var ohneAnimation = Transaction()
        ohneAnimation.disablesAnimations = true // the viewer fades itself in
        withTransaction(ohneAnimation) { auswahl.oeffnen(posten, bei: id) }
    }

    /// The shared selection decides what a tapped message opens; only an active scroll blocks the tap.
    func oeffnen(_ message: ChatMessage, in conversation: ConversationModel) {
        MedienPruefung.melden("zeile tippt \(message.id)")
        guard !inBewegung else {
            MedienPruefung.melden("zeile verworfen, Liste bewegt")
            return
        }
        var ohneAnimation = Transaction()
        ohneAnimation.disablesAnimations = true // the viewer fades itself in
        withTransaction(ohneAnimation) { auswahl.oeffnen(message, in: conversation) }
    }

    func schliessen() { auswahl.schliessen() }
    func bewegt(_ aktiv: Bool) { inBewegung = aktiv }
}

private struct PhoneMedienBuehne: ViewModifier {
    let conversation: ConversationModel?
    @State private var oeffner = PhoneMedienOeffner()

    func body(content: Content) -> some View {
        content
            .environment(oeffner)
            .fullScreenCover(isPresented: Binding(get: { oeffner.auswahl.istOffen },
                                                  set: { offen in if !offen { oeffner.schliessen() } }),
                             onDismiss: { BildKopieUebergabe.shared.praesentationZu() }) {
                PhoneMedienBetrachter(auswahl: oeffner.auswahl)
                    .presentationBackground(.clear)
            }
    }
}

/// Remembers when the list last moved.
private struct PhoneMedienScrollWache: ViewModifier {
    @Environment(PhoneMedienOeffner.self) private var oeffner: PhoneMedienOeffner?

    func body(content: Content) -> some View {
        content.onScrollPhaseChange { _, neu in
            oeffner?.bewegt(neu == .interacting || neu == .decelerating)
        }
    }
}

extension View {
    func phoneMedienBuehne(_ conversation: ConversationModel?) -> some View { modifier(PhoneMedienBuehne(conversation: conversation)) }
    func phoneMedienScrollWache() -> some View { modifier(PhoneMedienScrollWache()) }
}

/// One viewer for image, GIF, video, audio, PDF, Office, text, unknown and active content. It loads the
/// content itself, so the first tap opens it: the row no longer downloads before it presents anything.
struct PhoneMedienBetrachter: View {
    @Bindable var auswahl: MedienAuswahl
    @Environment(\.scenePhase) private var phase
    @State private var laden = MedienLaden()
    @State private var sichtbar = false
    @State private var zug: CGFloat = 0
    @State private var inhalt: MedienInhalt?
    @State private var bild: UIImage?
    /// A GIF loops in the gallery; a still picture leaves this nil.
    @State private var animation: AnimiertesBild?
    @State private var spieler: AVPlayer?
    @State private var wiedergabe: VideoWiedergabe?
    @State private var fortschritt: Double = 0
    @State private var fortschrittLauf: Task<Void, Never>?
    /// After a stream failure the retry uses the proven full download instead of the same stream.
    @State private var ohneStrom = false
    @State private var text: String?
    @State private var dekodierFehler: String?
    @State private var volleDaten: Data?
    @State private var vollGeladen = false
    @State private var shareURL: URL?
    /// The share write is held so closing or paging really ends it; `Task.isCancelled` alone would never be true.
    @State private var teilenTask: Task<URL?, Never>?
    /// Counts share runs: an overtaken write deletes its file instead of becoming `shareURL`.
    @State private var teilenLauf = 0
    @State private var neutraleDatei: URL?
    /// The picture editor above the viewer (#41).
    @State private var bearbeitet: BildEditorAuftrag?
    @FocusState private var tastenFokus: Bool

    private static let einblenden = Animation.easeOut(duration: 0.3)
    private static let ausblenden: Double = 0.2
    /// Pulled this far down, the viewer closes. One value for every kind.
    private static let schliessZug: CGFloat = 110

    private var posten: MedienPosten? { auswahl.aktuell }
    private var dateiURL: URL? { if case .datei(let url)? = inhalt { return url }; return nil }

    /// The original file of a still picture, once it is there; GIFs and other media are not edited.
    private var bearbeitbar: URL? {
        guard posten?.istBild == true, animation == nil, let url = dateiURL ?? shareURL,
              BildBearbeitbar.ist(url) else { return nil }
        return url
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black
                .opacity(sichtbar ? max(0.35, 1 - zug / 400) : 0)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                kopf.opacity(sichtbar ? 1 : 0)
                // Below the title bar, so the pull belongs to the handle and not to the bar above it.
                griff
                flaecheMitZug
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .offset(y: zug)
                    .opacity(sichtbar ? 1 : 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // The pull lives on the whole screen, so video, QuickLook, text, loading and error all close,
            // not only the picture with its own zoom surface.
            .simultaneousGesture(ziehGeste)
            .simultaneousGesture(blaetterGeste)
            // Hardware keyboard: a first responder that owns the Escape key command. The accessibility
            // action alone does not receive a real key.
            .background(PhoneEscapeWache { zu() }.frame(width: 0, height: 0).accessibilityHidden(true))
        }
        .overlay(alignment: .bottom) {
            if let posten { fuss(posten) }
        }
        .onAppear {
            withAnimation(Self.einblenden) { sichtbar = true }
            tastenFokus = true
            Task {
                ohneStrom = false
                await starte()
                #if DEBUG
                // Lab proof: the same path the button, Escape and the pull use.
                if MedienPruefung.aktiv, ProcessInfo.processInfo.environment["MNMEDIA_SCHLIESSEN"] == "1" {
                    try? await Task.sleep(for: .seconds(2))
                    MedienPruefung.melden("schliessen startet")
                    zu()
                }
                #endif
            }
        }
        .onChange(of: auswahl.index) { _, _ in
            ohneStrom = false
            Task { await starte() }
        }
        .onChange(of: phase) { _, neu in
            // A note or a film must not keep sounding once the app leaves the screen.
            if Sprachwiedergabe.endetImHintergrund(phaseAktiv: neu == .active) {
                spieler?.pause()
                Sprachwiedergabe.shared.beenden()
            }
        }
        // The editor covering the viewer still reads the shared file; it is not a way out.
        .onDisappear { if bearbeitet == nil { aufraeumen() } }
        .focusable()
        .focused($tastenFokus)
        .focusEffectDisabled()
        .onKeyPress(.escape) {
            zu()
            return .handled
        }
        .accessibilityAction(.escape) { zu() }
    }

    // MARK: - Content

    /// The picture brings its own downward pull; the screen-wide gesture skips it.
    @ViewBuilder private var flaecheMitZug: some View {
        flaeche
    }

    /// A picture pages through its own zoom surface; every other kind (video, QuickLook, text) takes the same
    /// horizontal swipe here, so the gallery pages through all media of the chat.
    private var blaetterGeste: some Gesture {
        DragGesture(minimumDistance: 24)
            .onEnded { wert in
                guard auswahl.istBildersammlung, posten?.istBild != true else { return }
                let breite = wert.translation.width
                guard abs(breite) > abs(wert.translation.height), abs(breite) > 60 else { return }
                if breite < 0 { auswahl.weiter() } else { auswahl.zurueck() }
            }
    }

    /// A deliberately downward pull closes; sideways and upward belong to the content.
    private var ziehGeste: some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { wert in
                guard posten?.istBild != true, istAbwaerts(wert) else { return }
                ziehen(wert.translation.height, fertig: false)
            }
            .onEnded { wert in
                guard posten?.istBild != true else { return }
                guard istAbwaerts(wert) else {
                    withAnimation(.spring(duration: 0.2)) { zug = 0 }
                    return
                }
                ziehen(wert.translation.height, fertig: true)
            }
    }

    private func istAbwaerts(_ wert: DragGesture.Value) -> Bool {
        wert.translation.height > 0 && abs(wert.translation.height) > abs(wert.translation.width)
    }

    @ViewBuilder private var flaeche: some View {
        if let bild, posten?.istBild == true {
            PhoneZoomBild(bild: bild, animation: animation, volleDaten: volleDaten,
                          weiter: blaettern) { strecke, fertig in
                ziehen(strecke, fertig: fertig)
            }
            .ignoresSafeArea(edges: .bottom)
            .accessibilityLabel("Bild")
            .accessibilityHint("Doppeltippen zoomt. Nach links oder rechts wischen blättert.")
            .accessibilityAdjustableAction { richtung in
                if richtung == .increment { auswahl.weiter() } else { auswahl.zurueck() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("medien.bild")
        } else if let spieler {
            PhonePlayerView(player: spieler)
                .ignoresSafeArea(edges: .bottom)
                .accessibilityIdentifier("medien.video")
                .overlay(alignment: .topTrailing) { ladepille }
        } else if let neutraleDatei {
            VStack(spacing: 12) {
                Image(systemName: "doc").font(.system(size: 42)).foregroundStyle(Theme.cyan)
                Text(anzeigeName).font(.footnote).foregroundStyle(.white).lineLimit(2)
                Text("Unbekannter Inhalt wird nicht angezeigt.")
                    .font(.caption2).foregroundStyle(.white.opacity(0.7))
                ShareLink(item: neutraleDatei) {
                    Label("Teilen oder sichern", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(24)
            .accessibilityIdentifier("medien.unbekannt")
        } else if let text {
            ScrollView {
                Text(text)
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundStyle(.white)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
            }
            .background(Theme.bgBase)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("medien.text")
        } else if let dateiURL {
            PhoneQuickLookDatei(url: dateiURL)
                .ignoresSafeArea(edges: .bottom)
                .accessibilityIdentifier("medien.datei")
        } else if let fehler = dekodierFehler ?? laden.fehlertext {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 30)).foregroundStyle(Theme.error)
                Text(fehler).font(.footnote).foregroundStyle(.white).multilineTextAlignment(.center)
                Button("Wiederholen") {
                    dekodierFehler = nil
                    // The stream failed: fall back to the proven full download rather than repeat it.
                    ohneStrom = true
                    Task { await starte() }
                }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("medien.wiederholen")
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("medien.fehler")
        } else {
            VStack(spacing: 10) {
                ProgressView().tint(.white)
                Text(anzeigeName).font(.footnote).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
            }
            .padding(24)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("medien.laden")
        }
    }

    /// Top bar: sender, date, share/save, close. Counter and caption sit at the bottom.
    private var kopf: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text(posten?.absender ?? anzeigeName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let datum = posten?.datum {
                    Text(datum.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            Spacer(minLength: 8)
            if let original = bearbeitbar {
                Button { bearbeitet = BildEditorAuftrag(aktuell: original, original: original) } label: {
                    symbol("pencil.tip.crop.circle")
                }
                .accessibilityLabel("Kopie bearbeiten")
                .accessibilityIdentifier("medien.bearbeiten")
            }
            if let dateiURL {
                ShareLink(item: dateiURL) { symbol("square.and.arrow.up") }
                    .accessibilityLabel("Teilen oder sichern")
                    .accessibilityIdentifier("medien.teilen")
            } else if let shareURL {
                // The original bytes with the sender's name, not the 2048-px display bitmap.
                ShareLink(item: shareURL) { symbol("square.and.arrow.up") }
                    .accessibilityLabel("Teilen oder sichern")
                    .accessibilityIdentifier("medien.teilen")
            }
            Button(action: zu) { symbol("xmark") }
                .accessibilityLabel("Schließen")
                .accessibilityIdentifier("medien.schliessen")
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
        .background(.black.opacity(0.35))
        .fullScreenCover(item: $bearbeitet) { auftrag in
            BildKopieEditor(original: auftrag.original, raum: auswahl.raumID) { uebergeben in
                bearbeitet = nil
                if uebergeben { zu() }
            }
        }
    }

    /// Bottom bar: counter, caption, "Im Chat zeigen".
    private func fuss(_ posten: MedienPosten) -> some View {
        HStack(spacing: 10) {
            Text("\(bildIndex + 1)/\(auswahl.bilder.count)")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.white.opacity(0.8))
                .accessibilityIdentifier("medien.zaehler")
            if let unterschrift = posten.unterschrift, !unterschrift.isEmpty {
                Text(unterschrift)
                    .font(.caption)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .accessibilityIdentifier("medien.unterschrift")
            }
            Spacer(minLength: 8)
            Button {
                NotificationCenter.default.post(name: .messingnoZeigeImChat, object: posten.id)
                zu()
            } label: {
                Label("Im Chat zeigen", systemImage: "bubble.left")
                    .font(.caption)
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("medien.imchat")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity)
        .background(.black.opacity(0.45))
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 38, height: 38)
            .background(Circle().fill(.black.opacity(0.55)))
            .overlay(Circle().stroke(.white.opacity(0.3)))
    }

    private var anzeigeName: String { posten?.anzeigeName ?? "Anhang" }

    /// Horizontal swipe pages through the chat's pictures; nil when there is only one.
    /// Swiping left goes forward, swiping right back – the usual direction of a photo pager.
    private var blaettern: ((CGFloat) -> Void)? {
        guard auswahl.istBildersammlung else { return nil }
        return { richtung in
            if richtung < -60 { auswahl.weiter() } else if richtung > 60 { auswahl.zurueck() }
        }
    }

    private var bildIndex: Int {
        guard let id = posten?.id else { return 0 }
        return auswahl.bilder.firstIndex { $0.id == id } ?? 0
    }

    /// Pull handle: a free strip below the title bar. It closes on a downward drag and leaves the content's
    /// own gestures alone; the content itself takes the same pull for video, QuickLook, text, loading and error.
    private var griff: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .contentShape(Rectangle())
            .gesture(DragGesture()
                .onChanged { ziehen($0.translation.height, fertig: false) }
                .onEnded { ziehen($0.translation.height, fertig: true) })
            .overlay(Capsule().fill(.white.opacity(0.5)).frame(width: 36, height: 4))
            .accessibilityElement()
            .accessibilityLabel("Schließen durch Ziehen nach unten")
            .accessibilityIdentifier("medien.griff")
    }

    // MARK: - Loading

    @discardableResult
    private func starte() async -> MedienInhalt? {
        aufraeumen()
        guard let posten else { return nil }
        let postenID = posten.id
        // A film starts from the cache or from the stream that is still filling it, so the first frame
        // appears while the rest arrives. Only when neither is possible does the old full download run.
        if !ohneStrom, posten.art == .video, let start = await posten.videoStart?(),
           auswahl.aktuell?.id == postenID {
            switch start {
            case .datei(let url):
                await Self.tonBereit()
                spieler = MedienTonfolge.videoStartet(url)
                // The finished file is a real file: Teilen and Sichern stay exactly as before.
                inhalt = .datei(url)
                MedienPruefung.melden("video aus cache \(posten.anzeigeName)")
            case .strom(let wiedergabe):
                await Self.tonBereit()
                self.wiedergabe = wiedergabe
                spieler = MedienTonfolge.videoStartet(asset: wiedergabe.asset)
                beobachte(wiedergabe.strom)
                MedienPruefung.melden("video strom \(posten.anzeigeName)")
            }
            return nil
        }
        let geladen = await laden.oeffnen({ try await posten.laden() }, raeume: posten.raeume)
        // The viewer may have moved on while the download ran.
        guard auswahl.aktuell?.id == postenID, let geladen else { return nil }
        inhalt = geladen
        switch geladen {
        case .daten(let daten):
            let entschluesselt = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard MedienBildpruefung.dekodierbar(daten),
                      let cg = MedienBild.cgBild(daten, maxPixel: 2048) else { return nil }
                // `preparingForDisplay` decodes the bitmap here, not when the view first draws it.
                return UIImage(cgImage: cg).preparingForDisplay() ?? UIImage(cgImage: cg)
            }.value
            guard let entschluesselt else {
                inhalt = nil
                bild = nil
                laden.schliessen()
                dekodierFehler = "Das Bild konnte nicht geöffnet werden."
                MedienPruefung.melden("bild fehler \(posten.anzeigeName)")
                return nil
            }
            // The viewer may have paged on while the picture was decoded.
            guard auswahl.aktuell?.id == postenID else { return nil }
            bild = entschluesselt
            volleDaten = daten
            vollGeladen = false
            // A GIF keeps looping in the gallery; the frames come from the same bytes as the chat row.
            animation = posten.art == .gif
                ? await AnimiertesBildCache.shared.bild(schluessel: posten.id, daten: daten)
                : nil
            await schreibeOriginal(daten, name: posten.name)
            guard auswahl.aktuell?.id == postenID else { return nil }
            MedienPruefung.melden("bild ok \(posten.anzeigeName)")
        case .datei(let url):
            if posten.art == .aktiverInhalt {
                text = await Self.sichererText(url)
                MedienPruefung.melden("aktiv als text \(posten.anzeigeName)")
            } else if posten.art == .video {
                #if os(iOS)
                // .playback keeps the film audible with the ring switch on silent. Off the main thread:
                // activating the session synchronously there blocks the UI.
                await Task.detached { try? AudioWiedergabe.sitzungStarten() }.value
                #endif
                // A running voice note ends before the film exists; the shared order keeps both viewers equal.
                let player = MedienTonfolge.videoStartet(url)
                spieler = player
                Task { [weak player] in
                    try? await Task.sleep(for: .seconds(1.2))
                    guard let player, player.timeControlStatus == .playing else { return }
                    MedienPruefung.melden("video spielt pos=\(String(format: "%.2f", player.currentTime().seconds))")
                }
            } else if posten.art == .audio {
                // QuickLook audio must not sound over a running voice note.
                Sprachwiedergabe.shared.beenden()
                #if os(iOS)
                await Task.detached { try? AudioWiedergabe.sitzungStarten() }.value
                #endif
                MedienPruefung.melden("datei ok \(posten.anzeigeName)")
            } else if posten.art.darfVorschau {
                MedienPruefung.melden("datei ok \(posten.anzeigeName)")
            } else {
                // Unknown files and archives are not shown as text or handed to a renderer: a neutral file view.
                neutraleDatei = url
                MedienPruefung.melden("datei neutral \(posten.anzeigeName)")
            }
        }
        return geladen
    }

    /// Active and unknown content is read as bounded text, off the main actor.
    private static func sichererText(_ url: URL) async -> String {
        await Task.detached(priority: .userInitiated) {
            let grenze = 1_000_000
            guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
            defer { try? handle.close() }
            let daten = (try? handle.read(upToCount: grenze)) ?? Data()
            return String(decoding: daten, as: UTF8.self)
        }.value
    }

    private func schreibeOriginal(_ daten: Data, name: String) async {
        teilenTask?.cancel()
        teilenLauf += 1
        let lauf = teilenLauf
        let postenID = posten?.id
        let ziel = FileManager.default.temporaryDirectory
            .appendingPathComponent(MedienName.teilenDateiname(fuer: name))
        let aufgabe = Task { () -> URL? in
            guard !Task.isCancelled else { return nil }
            let ok = await Task.detached(priority: .userInitiated) {
                do {
                    // A decrypted copy for sharing carries file protection from the first byte.
                    try daten.write(to: ziel, options: [.atomic, .completeFileProtection])
                    return true
                } catch {
                    return false
                }
            }.value
            // Closed or paged away while writing: the file goes and no stale share URL appears.
            guard ok, !Task.isCancelled, lauf == teilenLauf, auswahl.aktuell?.id == postenID else {
                if ok { try? FileManager.default.removeItem(at: ziel) }
                return nil
            }
            return ziel
        }
        teilenTask = aufgabe
        let fertig = await aufgabe.value
        // A newer run owns the state now; this one must not clear or overwrite it.
        guard lauf == teilenLauf else { return }
        teilenTask = nil
        if let fertig { shareURL = fertig }
    }

    /// Says how much of a still arriving film is already on disk. It disappears at 100 % and stays
    /// away for a film that came from the cache.
    @ViewBuilder private var ladepille: some View {
        if wiedergabe != nil, fortschritt < 1 {
            HStack(spacing: 8) {
                ProgressView(value: fortschritt).progressViewStyle(.linear).tint(Theme.cyan).frame(width: 72)
                Text("\(Int((fortschritt * 100).rounded())) %")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .padding(14)
            .accessibilityIdentifier("medien.video.fortschritt")
        }
    }

    /// Keeps the percentage line honest while the film is still arriving. The player already runs;
    /// this only says how much of the file is on disk. Only the actor enters the task — the
    /// `VideoWiedergabe` value itself is not sendable.
    private func beobachte(_ strom: MedienStrom) {
        fortschrittLauf?.cancel()
        fortschritt = 0
        fortschrittLauf = Task { [strom] in
            while !Task.isCancelled {
                let wert = await strom.fortschritt
                await MainActor.run { fortschritt = wert }
                // The verified file turns the film into a normal file: Teilen and Sichern appear.
                if let datei = await strom.datei {
                    await MainActor.run { inhalt = .datei(datei) }
                    return
                }
                if await strom.istFertig {
                    if await strom.istFehler {
                        await MainActor.run {
                            dekodierFehler = "Das Video konnte nicht geladen werden."
                            spieler?.pause()
                        }
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// `.playback` keeps the film audible with the ring switch on silent. Off the main thread:
    /// activating the session synchronously there blocks the UI.
    private static func tonBereit() async {
        await Task.detached { try? AudioWiedergabe.sitzungStarten() }.value
    }

    private func aufraeumen() {
        teilenTask?.cancel()
        teilenTask = nil
        teilenLauf += 1
        spieler?.pause()
        spieler = nil
        fortschrittLauf?.cancel()
        fortschrittLauf = nil
        wiedergabe?.beende()
        wiedergabe = nil
        fortschritt = 0
        bild = nil
        animation = nil
        if let shareURL { try? FileManager.default.removeItem(at: shareURL) }
        shareURL = nil
        neutraleDatei = nil
        text = nil
        dekodierFehler = nil
        laden.schliessen()
        inhalt = nil
    }

    // MARK: - Gestures and closing

    private func ziehen(_ strecke: CGFloat, fertig: Bool) {
        guard fertig else {
            zug = max(0, strecke)
            return
        }
        if strecke > Self.schliessZug {
            zu()
        } else {
            withAnimation(.spring(duration: 0.25)) { zug = 0 }
        }
    }

    private func zu() {
        let datei = dateiURL
        withAnimation(.easeIn(duration: Self.ausblenden)) { sichtbar = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.ausblenden) {
            aufraeumen()
            if let datei {
                MedienPruefung.melden("geschlossen datei=\(FileManager.default.fileExists(atPath: datei.path) ? "liegt" : "weg")")
            } else {
                MedienPruefung.melden("geschlossen")
            }
            auswahl.schliessen()
        }
    }
}

/// QuickLook for PDF, Office, audio, text and unknown files. Embedded, without its own bar: the viewer's
/// top bar and pull handle close it, so it never ends in a preview without a way out.
private struct PhoneQuickLookDatei: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        context.coordinator.url = url
        controller.refreshCurrentPreviewItem()
    }

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}

struct PhonePlayerView: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.showsPlaybackControls = true
        // Sound goes through the playback session the voice notes use, so a film is audible with the ring
        // switch on silent as well.
        controller.entersFullScreenWhenPlaybackBegins = false
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }
}

/// A picture that is fully visible when it opens, zoomable, and swiped left/right when other pictures are
/// in the same chat. `UIScrollView` does the zoom: a SwiftUI `ScrollView` proposes no size and would show
/// only the picture's upper left corner.
struct PhoneZoomBild: UIViewRepresentable {
    let bild: UIImage
    /// A GIF's frame set; the scroll view loops it in place of the still picture.
    let animation: AnimiertesBild?
    /// Full bytes for the zoom; the first decode happens at display size.
    let volleDaten: Data?
    /// Horizontal swipe for paging; nil when there is nothing to page.
    let weiter: ((CGFloat) -> Void)?
    /// Downward pull, and whether the finger already lifted.
    let ziehen: (CGFloat, Bool) -> Void

    func makeUIView(context: Context) -> PhoneBildScroll {
        let view = PhoneBildScroll(bild: bild, volleDaten: volleDaten)
        view.ziehen = ziehen
        view.weiter = weiter
        view.setzeAnimation(animation)
        return view
    }

    func updateUIView(_ view: PhoneBildScroll, context: Context) {
        view.ziehen = ziehen
        view.weiter = weiter
        view.setzeBild(bild)
        view.setzeAnimation(animation)
        view.setzeVolleDaten(volleDaten)
    }
}

final class PhoneBildScroll: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    var ziehen: (CGFloat, Bool) -> Void = { _, _ in }
    var weiter: ((CGFloat) -> Void)?
    private let bildAnsicht: UIImageView
    /// The picture last handed in by SwiftUI; the shown one may already be the full image or a GIF frame.
    private var vorschau: UIImage
    private var volleDaten: Data?
    private var animation: AnimiertesBild?
    private var vollGeladen = false
    private var gemessen = CGSize.zero
    private var behalteZoom = false
    private lazy var zug = UIPanGestureRecognizer(target: self, action: #selector(gezogen))

    init(bild: UIImage, volleDaten: Data?) {
        bildAnsicht = UIImageView(image: bild)
        vorschau = bild
        self.volleDaten = volleDaten
        super.init(frame: .zero)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 4
        bouncesZoom = true
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityIdentifier = "medien.bild"
        accessibilityLabel = "Bild"
        accessibilityValue = "1.0"
        bildAnsicht.contentMode = .scaleAspectFit
        addSubview(bildAnsicht)
        let doppelt = UITapGestureRecognizer(target: self, action: #selector(doppeltGetippt(_:)))
        doppelt.numberOfTapsRequired = 2
        addGestureRecognizer(doppelt)
        zug.delegate = self
        zug.maximumNumberOfTouches = 1 // two fingers zoom
        addGestureRecognizer(zug)
    }

    required init?(coder: NSCoder) { fatalError("nicht aus einem Storyboard") }

    /// A pager fills its area; the picture is fitted inside, never used as the view's own size.
    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric) }

    /// Paging swaps the picture inside the same scroll view: reset zoom and fit the new one.
    func setzeBild(_ bild: UIImage) {
        // Compare with the last handed-in picture, not the shown one: after the full image or a GIF took
        // its place, every SwiftUI update would otherwise swap the preview back and reset the zoom (#40).
        guard vorschau !== bild else { return }
        vorschau = bild
        bildAnsicht.image = bild
        gemessen = .zero
        if !behalteZoom { zoomScale = 1 }
        setNeedsLayout()
    }

    /// A page turn brings new bytes: the old full image must not be shown for the new one.
    func setzeVolleDaten(_ daten: Data?) {
        guard daten != volleDaten else { return }
        volleDaten = daten
        vollGeladen = false
    }

    /// A GIF loops here instead of as a still picture; a normal picture stops the loop and keeps its image.
    func setzeAnimation(_ neu: AnimiertesBild?) {
        guard let neu else {
            guard animation != nil else { return }
            animation = nil
            bildAnsicht.stopAnimating()
            bildAnsicht.animationImages = nil
            gemessen = .zero
            setNeedsLayout()
            return
        }
        animation = neu
        if bildAnsicht.animationImages?.count != neu.bilder.count {
            bildAnsicht.animationImages = neu.bilder
        }
        bildAnsicht.image = nil
        bildAnsicht.animationDuration = max(0.02, neu.gesamt)
        bildAnsicht.animationRepeatCount = 0
        if !bildAnsicht.isAnimating { bildAnsicht.startAnimating() }
    }

    /// Beim ersten Doppeltipp die volle Auflösung nachladen; der Zoom bleibt stehen.
    private func ladeVollbild() {
        // A loop keeps its decoded frames; swapping in one full-size still would freeze it.
        guard animation == nil else { return }
        guard !vollGeladen, let daten = volleDaten else { return }
        vollGeladen = true
        Task { [weak self] in
            let voll = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                // Even the zoom view is bounded: 4096 px is far more than any screen needs.
                guard let cg = MedienBild.cgBild(daten, maxPixel: 4096) else { return nil }
                return UIImage(cgImage: cg).preparingForDisplay() ?? UIImage(cgImage: cg)
            }.value
            guard let self, let voll else { return }
            self.behalteZoom = true
            self.bildAnsicht.image = voll
            self.gemessen = .zero
            self.setNeedsLayout()
            self.layoutIfNeeded()
            self.behalteZoom = false
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bildGroesse = bildAnsicht.image?.size ?? animation?.standbild.size
        guard let groesse = bildGroesse, groesse.width > 0, groesse.height > 0 else { return }
        let faktor = min(bounds.width / groesse.width, bounds.height / groesse.height)
        let ziel = CGSize(width: groesse.width * faktor, height: groesse.height * faktor)
        // `frame` carries the zoom transform and differs on every zoom step; compare the unscaled bounds,
        // or each layout pass during a pinch or double tap would snap back to 1× (#40).
        guard bounds.size != gemessen || bildAnsicht.bounds.size != ziel else { return }
        gemessen = bounds.size
        if !behalteZoom { zoomScale = 1 }
        // A kept zoom (full image swapped in) keeps its scale: size unscaled, content scaled from the origin.
        let skala = zoomScale
        bildAnsicht.bounds = CGRect(origin: .zero, size: ziel)
        bildAnsicht.center = CGPoint(x: ziel.width * skala / 2, y: ziel.height * skala / 2)
        contentSize = CGSize(width: ziel.width * skala, height: ziel.height * skala)
        mitteHalten()
    }

    /// A narrow picture stays centered instead of sticking to the top left.
    private func mitteHalten() {
        let x = max(0, (bounds.width - contentSize.width) / 2)
        let y = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { bildAnsicht }
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        mitteHalten()
        accessibilityValue = String(format: "%.1f", zoomScale)
        // A pinch needs the full resolution as much as a double tap; the loader runs once per picture.
        if zoomScale > 1 { ladeVollbild() }
    }

    @objc private func doppeltGetippt(_ tipp: UITapGestureRecognizer) {
        guard zoomScale == 1 else { return setZoomScale(1, animated: true) }
        ladeVollbild()
        let punkt = tipp.location(in: bildAnsicht)
        let breite = bounds.width / 2.5, hoehe = bounds.height / 2.5
        zoom(to: CGRect(x: punkt.x - breite / 2, y: punkt.y - hoehe / 2, width: breite, height: hoehe), animated: true)
    }

    @objc private func gezogen(_ zug: UIPanGestureRecognizer) {
        // Whoever zooms does not want to close. Only a deliberate lift closes; a horizontal swipe pages.
        let verschiebung = zug.translation(in: self)
        let strecke = zoomScale == 1 ? verschiebung.y : 0
        switch zug.state {
        case .changed:
            if abs(verschiebung.x) <= abs(verschiebung.y) { ziehen(strecke, false) }
        case .ended:
            if abs(verschiebung.x) > abs(verschiebung.y), zoomScale == 1, let weiter {
                weiter(verschiebung.x)
            } else {
                ziehen(strecke, true)
            }
        case .cancelled, .failed: ziehen(0, true)
        default: break
        }
    }

    /// Downwards while unzoomed closes; sideways pages; everything else belongs to panning the zoomed picture.
    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture === zug else { return super.gestureRecognizerShouldBegin(gesture) }
        guard zoomScale == 1 else { return false }
        let tempo = zug.velocity(in: self)
        return abs(tempo.x) > 40 || tempo.y > abs(tempo.x)
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// A zero-size first responder for a real hardware keyboard: Escape calls the same close function as the
/// button. SwiftUI's `onKeyPress` needs focus; this controller takes the responder role when the viewer shows.
private struct PhoneEscapeWache: UIViewControllerRepresentable {
    let schliessen: () -> Void

    func makeUIViewController(context: Context) -> EscapeController {
        let controller = EscapeController()
        controller.schliessen = schliessen
        return controller
    }

    func updateUIViewController(_ controller: EscapeController, context: Context) {
        controller.schliessen = schliessen
    }
}

final class EscapeController: UIViewController {
    var schliessen: () -> Void = {}

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escapeGedrueckt))]
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let codes = presses.compactMap { $0.key?.keyCode.rawValue }.map(String.init).joined(separator: ",")
        probe("druck \(codes)")
        super.pressesBegan(presses, with: event)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        probe("wache da")
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            probe("firstResponder=\(self.becomeFirstResponder())")
        }
    }

    @objc private func escapeGedrueckt() {
        probe("escape gedrueckt")
        schliessen()
    }

    /// Lab probe only: proves whether the key command is reachable at all in this simulator.
    private func probe(_ text: String) {
        guard ProcessInfo.processInfo.environment["MNMEDIA_PRUEFUNG"] == "1" else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("escape-probe.txt")
        let alt = (try? Data(contentsOf: url)) ?? Data()
        try? (alt + Data("\(text)\n".utf8)).write(to: url)
    }
}
