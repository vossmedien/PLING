#if os(macOS)
import AppKit
import AVKit
import MNCore
import SwiftUI
import UniformTypeIdentifiers

/// The Mac viewer for every attachment. Same items, same loader and same closing rules as the iPhone:
/// Escape, the close button and a pull on the handle close it, and the chat stays where it was.
struct MedienBetrachterMac: View {
    @Bindable var auswahl: MedienAuswahl
    @Environment(\.dismiss) private var dismiss
    @State private var laden = MedienLaden()
    @State private var inhalt: MedienInhalt?
    @State private var bild: NSImage?
    /// A GIF loops in the gallery like in the chat; a still picture leaves this nil.
    @State private var animation: AnimiertesBild?
    @State private var spieler: AVPlayer?
    @State private var wiedergabe: VideoWiedergabe?
    @State private var fortschritt: Double = 0
    @State private var fortschrittLauf: Task<Void, Never>?
    /// After a stream failure the retry uses the proven full download instead of the same stream.
    @State private var ohneStrom = false
    @State private var text: String?
    @State private var zoom: CGFloat = 1
    @State private var zoomBasis: CGFloat = 1
    @State private var dekodierFehler: String?
    @State private var volleDaten: Data?
    @State private var vollGeladen = false
    @State private var shareURL: URL?
    @State private var neutraleDatei: URL?
    @FocusState private var tastenFokus: Bool
    @State private var sicherFehler: String?
    @State private var tonLaeuft = false
    @State private var tonBeobachter: NSObjectProtocol?
    @State private var quickLook = QuickLookHandle()
    /// Two-finger horizontal swipes page the gallery; installed only while this viewer is on screen.
    @State private var wisch = MacWischHelfer()
    /// The picture editor above the viewer (#41); paging rests while it is open.
    @State private var bearbeitet: BildEditorAuftrag?

    private var posten: MedienPosten? { auswahl.aktuell }
    private var dateiURL: URL? { if case .datei(let url)? = inhalt { return url }; return nil }

    /// The original file of a still picture, once it is there; GIFs and other media are not edited.
    private var bearbeitbar: URL? {
        guard posten?.istBild == true, animation == nil, let url = dateiURL ?? shareURL,
              BildBearbeitbar.ist(url) else { return nil }
        return url
    }

    var body: some View {
        VStack(spacing: 0) {
            kopf
            Divider().overlay(Theme.line)
            buehne
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.bgBase)
            if let posten { fuss(posten) }
        }
        // The size is a proposal, not a fixed frame: the picture is fitted into whatever the sheet or window
        // really gives, and it follows when that changes.
        .frame(minWidth: 520, idealWidth: rahmen.width, maxWidth: .infinity,
               minHeight: 400, idealHeight: rahmen.height, maxHeight: .infinity)
        .background(Theme.bgBase)
        .sheet(item: $bearbeitet) { auftrag in
            BildKopieEditor(original: auftrag.original, raum: auswahl.raumID) { uebergeben in
                bearbeitet = nil
                if uebergeben { schliessen() }
            }
        }
        .alert("Sichern fehlgeschlagen", isPresented: Binding(get: { sicherFehler != nil },
                                                              set: { if !$0 { sicherFehler = nil } })) {
            Button("OK") { sicherFehler = nil }
        } message: {
            Text(sicherFehler ?? "")
        }
        .task(id: auswahl.index) {
            tastenFokus = true
            ohneStrom = false
            await starte()
            #if DEBUG
            // Lab proof: the close path the button, Escape and the pull all use.
            if MedienPruefung.aktiv, ProcessInfo.processInfo.environment["MNMEDIA_SCHLIESSEN"] == "1" {
                try? await Task.sleep(for: .seconds(2))
                MedienPruefung.melden("schliessen startet")
                schliessen()
            }
            if MedienPruefung.aktiv, let runden = Int(ProcessInfo.processInfo.environment["MNMEDIA_QUICKLOOK_HAST"] ?? "") {
                await quickLookHast(runden)
            }
            #endif
        }
        .onAppear {
            wisch.weiter = { if bearbeitet == nil { auswahl.weiter() } }
            wisch.zurueck = { if bearbeitet == nil { auswahl.zurueck() } }
            wisch.starten()
        }
        .onChange(of: zoom) { _, neu in wisch.zoom = neu }
        .onDisappear { wisch.beenden() }
        .onDisappear { if bearbeitet == nil { aufraeumen() } }
        .onChange(of: auswahl.index) { _, neu in MedienPruefung.melden("bild \(neu)") }
        .focusable()
        .focused($tastenFokus)
        .onKeyPress(.leftArrow) { auswahl.zurueck(); return .handled }
        .onKeyPress(.rightArrow) { auswahl.weiter(); return .handled }
    }

    // MARK: - Chrome

    private var kopf: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.cyan)
            VStack(alignment: .leading, spacing: 0) {
                Text(posten?.absender ?? posten?.anzeigeName ?? "Anhang")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                if let datum = posten?.datum {
                    Text(datum.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer(minLength: 12)
            if let original = bearbeitbar {
                Button { bearbeitet = BildEditorAuftrag(aktuell: original, original: original) } label: {
                    Label("Bearbeiten", systemImage: "pencil.tip.crop.circle")
                }
                .buttonStyle(.borderless)
                .keyboardShortcut("e", modifiers: .command)
                .help("Kopie bearbeiten (⌘E)")
                .accessibilityIdentifier("medien.bearbeiten")
            }
            if let dateiURL {
                ShareLink(item: dateiURL) {
                    Label("Teilen", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("medien.teilen")
            } else if let shareURL {
                // The original file, not the reduced display image.
                ShareLink(item: shareURL) {
                    Label("Teilen", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("medien.teilen")
            }
            if case .datei(let url)? = inhalt {
                Button { sichern(url) } label: { Label("Sichern", systemImage: "arrow.down.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("medien.sichern")
            } else if case .daten(let daten)? = inhalt, posten?.istBild == true {
                Button { sichern(daten, name: posten?.anzeigeName ?? "bild") } label: {
                    Label("Sichern", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("medien.sichern")
            }
            Button("Fertig") { schliessen() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("medien.schliessen")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func fuss(_ posten: MedienPosten) -> some View {
        HStack(spacing: 10) {
            Text("\(bildIndex + 1)/\(auswahl.bilder.count)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .accessibilityIdentifier("medien.zaehler")
            if let unterschrift = posten.unterschrift, !unterschrift.isEmpty {
                Text(unterschrift)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .accessibilityIdentifier("medien.unterschrift")
            }
            Spacer(minLength: 8)
            Button {
                NotificationCenter.default.post(name: .messingnoZeigeImChat, object: posten.id)
                schliessen()
            } label: {
                Label("Im Chat zeigen", systemImage: "bubble.left")
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("medien.imchat")
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Theme.bgSurface)
    }

    private var symbol: String {
        switch posten?.art {
        case .bild, .gif: "photo"
        case .video: "play.rectangle"
        case .audio: "waveform"
        case .pdf, .office: "doc.richtext"
        case .aktiverInhalt: "text.alignleft"
        default: "doc"
        }
    }

    /// The content between the paging arrows. A collection gets one arrow at the left and one at the right edge,
    /// vertically centred, as Photos and Quick Look place them. They stand in their own columns beside the content,
    /// so they cover neither the picture nor a bar, and they are the only ones: the header has none.
    private var buehne: some View {
        HStack(spacing: 0) {
            if auswahl.istBildersammlung {
                pfeil("chevron.left.circle.fill", hilfe: "Vorheriges Bild", kennung: "medien.zurueck") { auswahl.zurueck() }
            }
            flaeche.frame(maxWidth: .infinity, maxHeight: .infinity)
            if auswahl.istBildersammlung {
                // Backwards may still load older media; forwards ends at the newest one.
                pfeil("chevron.right.circle.fill", hilfe: "Nächstes Bild", kennung: "medien.weiter",
                      aktiv: auswahl.index + 1 < auswahl.bilder.count) { auswahl.weiter() }
            }
        }
    }

    private func pfeil(_ symbol: String, hilfe: String, kennung: String, aktiv: Bool = true,
                       aktion: @escaping () -> Void) -> some View {
        Button(action: aktion) {
            Image(systemName: symbol).font(.system(size: 28))
                .foregroundStyle(.white, Theme.cyan)
                .frame(width: 52).frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!aktiv)
        .opacity(aktiv ? 1 : 0.3)
        .help(hilfe)
        .accessibilityLabel(hilfe)
        .accessibilityIdentifier(kennung)
    }

    /// Fitted: the whole picture inside the area the viewer really has, never above its own size. Only a zoom
    /// makes the content larger than the area, and only then it scrolls and shows scroll bars.
    private func bildFlaeche(_ bild: NSImage) -> some View {
        GeometryReader { geo in
            let passend = Self.eingepasst(bild.size, in: geo.size)
            let mass = MedienPruefung.aktiv
                ? "flaeche=\(Int(geo.size.width))x\(Int(geo.size.height)) bild=\(Int(bild.size.width))x\(Int(bild.size.height)) "
                    + "gezeigt=\(Int(passend.width * zoom))x\(Int(passend.height * zoom)) zoom=\(String(format: "%.2f", zoom))"
                : ""
            let balken = zoom > 1 && NSScroller.preferredScrollerStyle == .legacy
                ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
            ScrollView(zoom > 1 ? [.horizontal, .vertical] : []) {
                Group {
                    if let animation {
                        // The frames keep their own aspect; the box already has it, so nothing is cropped.
                        AnimiertesBildFlaeche(bild: animation, spielt: true)
                            .aspectRatio(aspekt(animation), contentMode: .fit)
                    } else {
                        Image(nsImage: bild).resizable().scaledToFit()
                    }
                }
                .frame(width: passend.width * zoom, height: passend.height * zoom)
                // Centred while the picture is smaller than the area. Permanent scroll bars take their width
                // from that area; without leaving it free, one bar would always bring the other one along.
                .frame(minWidth: geo.size.width - balken, minHeight: geo.size.height - balken)
            }
            // `.never`, not `.hidden`: with a mouse attached `.hidden` still shows the thick bars.
            .scrollIndicators(zoom > 1 ? .automatic : .never)
            .defaultScrollAnchor(.center)
            .gesture(MagnificationGesture()
                .onChanged { wert in
                    zoom = max(1, min(4, zoomBasis * wert))
                    if zoom > 1.05 { ladeVollbild() }
                }
                .onEnded { _ in
                    // A pinch that ends next to fitted is fitted: no zoom that nobody can see.
                    if zoom < 1.05 { zoom = 1 }
                    zoomBasis = zoom
                })
            .onTapGesture(count: 2) {
                zoom = zoom > 1 ? 1 : 2
                zoomBasis = zoom
            }
            .accessibilityIdentifier("medien.bild")
            .accessibilityValue(String(format: "%.2f", zoom))
            .onChange(of: mass, initial: true) { _, neu in
                if !neu.isEmpty { MedienPruefung.melden("einpassung \(neu)") }
            }
        }
    }

    /// The largest size that shows `bild` whole inside `flaeche` with a margin around it, at most 100 %.
    static func eingepasst(_ bild: CGSize, in flaeche: CGSize, rand: CGFloat = 20) -> CGSize {
        guard bild.width > 0, bild.height > 0 else { return .zero }
        let platz = CGSize(width: max(1, flaeche.width - 2 * rand), height: max(1, flaeche.height - 2 * rand))
        let faktor = min(1, platz.width / bild.width, platz.height / bild.height)
        return CGSize(width: bild.width * faktor, height: bild.height * faktor)
    }

    @ViewBuilder private var flaeche: some View {
        if let bild, posten?.istBild == true {
            bildFlaeche(bild)
        } else if let spieler {
            if posten?.art == .audio {
                VStack(spacing: 14) {
                    Image(systemName: "waveform").font(.system(size: 46)).foregroundStyle(Theme.cyan)
                    Text(posten?.anzeigeName ?? "Audio").font(.system(size: 13)).foregroundStyle(Theme.textPrimary)
                    Button(tonLaeuft ? "Pause" : "Abspielen") { tonUmschalten() }
                        .accessibilityIdentifier("medien.audio.umschalten")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("medien.audio")
            } else {
                CameraPlayerView(player: spieler)
                    .accessibilityIdentifier("medien.video")
                    .overlay(alignment: .topTrailing) { ladepille }
            }
        } else if let neutraleDatei {
            VStack(spacing: 12) {
                Image(systemName: "doc").font(.system(size: 44)).foregroundStyle(Theme.cyan)
                Text(posten?.anzeigeName ?? "Datei").font(.system(size: 13)).foregroundStyle(Theme.textPrimary)
                Text("Unbekannter Inhalt wird nicht angezeigt.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                HStack(spacing: 12) {
                    ShareLink(item: neutraleDatei) { Label("Teilen", systemImage: "square.and.arrow.up") }
                    Button { sichern(neutraleDatei) } label: { Label("Sichern", systemImage: "arrow.down.circle") }
                }
            }
            .padding(24)
            .accessibilityIdentifier("medien.unbekannt")
        } else if let text {
            ScrollView {
                Text(text).font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(18)
            }
            .accessibilityIdentifier("medien.text")
        } else if let dateiURL, posten?.art.darfVorschau == true {
            // Active content waits for its text here: it never reaches QuickLook, not even while it is read.
            MedienQuickLook(url: dateiURL, handle: quickLook)
                .accessibilityIdentifier("medien.datei")
        } else if let fehler = dekodierFehler ?? laden.fehlertext {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 30)).foregroundStyle(Theme.error)
                Text(fehler).font(.system(size: 13)).foregroundStyle(Theme.textPrimary)
                Button("Wiederholen") {
                    dekodierFehler = nil
                    // The stream failed: fall back to the proven full download rather than repeat it.
                    ohneStrom = true
                    Task { await starte() }
                }
                    .accessibilityIdentifier("medien.wiederholen")
            }
            .padding(24)
        } else {
            VStack(spacing: 10) {
                ProgressView().controlSize(.large)
                Text("Wird geladen …").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            .padding(24)
        }
    }

    // MARK: - Loading

    private func starte() async {
        aufraeumen()
        // The next picture starts fitted, and the swipe pages again while it is still loading.
        zoom = 1
        zoomBasis = 1
        guard let posten else { return }
        let postenID = posten.id
        // A film starts from the cache or from the stream that is still filling it, so the first frame
        // appears while the rest arrives. Only when neither is possible does the old full download run.
        if !ohneStrom, posten.art == .video, let start = await posten.videoStart?(),
           auswahl.aktuell?.id == postenID {
            switch start {
            case .datei(let url):
                spieler = MedienTonfolge.videoStartet(url)
                // The finished file is a real file: Teilen and Sichern stay exactly as before.
                inhalt = .datei(url)
                MedienPruefung.melden("video aus cache \(posten.anzeigeName)")
            case .strom(let wiedergabe):
                self.wiedergabe = wiedergabe
                spieler = MedienTonfolge.videoStartet(asset: wiedergabe.asset)
                beobachte(wiedergabe.strom)
                MedienPruefung.melden("video strom \(posten.anzeigeName)")
            }
            zoom = 1
            zoomBasis = 1
            return
        }
        guard let geladen = await laden.oeffnen({ try await posten.laden() }, raeume: posten.raeume),
              auswahl.aktuell?.id == postenID else { return }
        inhalt = geladen
        zoom = 1
        zoomBasis = 1
        switch geladen {
        case .daten(let daten):
            let entschluesselt = await Task.detached(priority: .userInitiated) { () -> NSImage? in
                guard MedienBildpruefung.dekodierbar(daten),
                      let cg = MedienBild.cgBild(daten, maxPixel: 2048) else { return nil }
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }.value
            guard let entschluesselt else {
                inhalt = nil
                bild = nil
                laden.schliessen()
                dekodierFehler = "Das Bild konnte nicht geöffnet werden."
                MedienPruefung.melden("bild fehler \(posten.anzeigeName)")
                return
            }
            bild = entschluesselt
            volleDaten = daten
            vollGeladen = false
            // A GIF is decoded as its frame set; the static picture above stays the first frame for the moment
            // before the loop starts.
            animation = posten.art == .gif
                ? await AnimiertesBildCache.shared.bild(schluessel: posten.id, daten: daten)
                : nil
            await schreibeOriginal(daten, name: posten.name)
            MedienPruefung.melden("bild ok \(posten.anzeigeName)")
        case .datei(let url):
            if posten.art == .aktiverInhalt {
                text = await Self.sichererText(url)
                MedienPruefung.melden("aktiv als text \(posten.anzeigeName)")
            } else if posten.art == .video {
                // A running voice note ends before the film exists; the shared order keeps both viewers equal.
                let player = MedienTonfolge.videoStartet(url)
                spieler = player
                Task { [weak player] in
                    try? await Task.sleep(for: .seconds(1.2))
                    guard let player, player.timeControlStatus == .playing else { return }
                    MedienPruefung.melden("video spielt pos=\(String(format: "%.2f", player.currentTime().seconds))")
                }
            } else if posten.art == .audio {
                // The tone gets its own player: closing pauses it and the lab can prove the stop.
                let player = MedienTonfolge.audioStartet(url)
                spieler = player
                tonLaeuft = true
                if let item = player.currentItem {
                    tonBeobachter = NotificationCenter.default.addObserver(
                        forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { _ in
                        Task { @MainActor in tonLaeuft = false }
                    }
                }
                player.play()
                Task { [weak player] in
                    try? await Task.sleep(for: .seconds(1.2))
                    guard let player, player.timeControlStatus == .playing else { return }
                    MedienPruefung.melden("audio spielt pos=\(String(format: "%.2f", player.currentTime().seconds))")
                }
            } else if posten.art.darfVorschau {
                MedienPruefung.melden("datei ok \(posten.anzeigeName)")
            } else {
                neutraleDatei = url
                MedienPruefung.melden("datei neutral \(posten.anzeigeName)")
            }
        }
    }

    /// Says how much of a still arriving film is already on disk. It disappears at 100 % and stays
    /// away for a film that came from the cache.
    @ViewBuilder private var ladepille: some View {
        if wiedergabe != nil, fortschritt < 1 {
            HStack(spacing: 8) {
                ProgressView(value: fortschritt).progressViewStyle(.linear)
                    .tint(Theme.cyan).frame(width: 84)
                Text("\(Int((fortschritt * 100).rounded())) %")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.line))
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

    private func tonUmschalten() {
        guard let spieler else { return }
        if tonLaeuft { spieler.pause() } else { spieler.play() }
        tonLaeuft.toggle()
    }

    private static func sichererText(_ url: URL) async -> String {
        await Task.detached(priority: .userInitiated) {
            let grenze = 1_000_000
            guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
            defer { try? handle.close() }
            let daten = (try? handle.read(upToCount: grenze)) ?? Data()
            return String(decoding: daten, as: UTF8.self)
        }.value
    }

    /// Beim ersten Zoom die volle Auflösung nachladen; die Anzeige war nur verkleinert dekodiert.
    private func ladeVollbild() {
        guard !vollGeladen, let daten = volleDaten else { return }
        vollGeladen = true
        Task {
            let voll = await Task.detached(priority: .userInitiated) { () -> NSImage? in
                guard let cg = MedienBild.cgBild(daten, maxPixel: 4096) else { return nil }
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }.value
            guard let voll else { return }
            bild = voll
        }
    }

    private func schreibeOriginal(_ daten: Data, name: String) async {
        let ziel = FileManager.default.temporaryDirectory
            .appendingPathComponent(MedienName.teilenDateiname(fuer: name))
        let ok = await Task.detached(priority: .userInitiated) {
            (try? daten.write(to: ziel, options: .atomic)) != nil
        }.value
        guard ok, !Task.isCancelled else {
            if ok { try? FileManager.default.removeItem(at: ziel) }
            return
        }
        shareURL = ziel
    }

    private func aufraeumen() {
        // QuickLook closes while still mounted; it keeps audio and decoding running until `close()`.
        quickLook.schliessen()
        if let spieler, posten?.art == .audio {
            spieler.pause()
            MedienPruefung.melden("audio gestoppt rate=\(String(format: "%.1f", spieler.rate))")
        }
        spieler?.pause()
        spieler = nil
        fortschrittLauf?.cancel()
        fortschrittLauf = nil
        wiedergabe?.beende()
        wiedergabe = nil
        fortschritt = 0
        if let tonBeobachter { NotificationCenter.default.removeObserver(tonBeobachter) }
        tonBeobachter = nil
        tonLaeuft = false
        bild = nil
        if let shareURL { try? FileManager.default.removeItem(at: shareURL) }
        shareURL = nil
        neutraleDatei = nil
        volleDaten = nil
        vollGeladen = false
        animation = nil
        text = nil
        dekodierFehler = nil
        laden.schliessen()
        inhalt = nil
    }

    #if DEBUG
    /// Lab proof for #83: a preview opened, switched and closed in quick succession, each step without a frame
    /// in between. Switching cleans up and shows a file again before SwiftUI draws; closing cleans up twice
    /// (the button, then the disappearing sheet). QuickLook aborts on a `close()` of a view that is not active.
    private func quickLookHast(_ runden: Int) async {
        for runde in 1...runden {
            var versuche = 0
            while dateiURL == nil || !quickLook.istAktiv {
                versuche += 1
                guard versuche <= 100 else { MedienPruefung.melden("quicklook hast nicht bereit runde=\(runde)"); return }
                try? await Task.sleep(for: .milliseconds(50))
            }
            let geoeffnet = inhalt
            aufraeumen()
            inhalt = geoeffnet
            await Task.yield()
            aufraeumen()
            aufraeumen()
            MedienPruefung.melden("quicklook hast runde=\(runde)")
            await starte()
        }
        MedienPruefung.melden("quicklook hast ok runden=\(runden)")
    }
    #endif

    private func schliessen() {
        let datei = dateiURL
        aufraeumen()
        if let datei {
            MedienPruefung.melden("geschlossen datei=\(FileManager.default.fileExists(atPath: datei.path) ? "liegt" : "weg")")
        } else {
            MedienPruefung.melden("geschlossen")
        }
        auswahl.schliessen()
        dismiss()
    }

    // MARK: - Size and saving

    /// The size the viewer asks for. A collection keeps one size, so the arrows stay under the pointer while
    /// paging; a single picture gets a sheet of its own size. It never asks for more than the screen has.
    private var rahmen: CGSize {
        let screen = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.size ?? CGSize(width: 1200, height: 800)
        let grenze = CGSize(width: min(1200, screen.width * 0.86), height: min(900, screen.height * 0.86))
        if auswahl.istBildersammlung { return grenze }
        guard posten?.istBild == true, let groesse = bild?.size else {
            return CGSize(width: min(900, grenze.width), height: min(680, grenze.height))
        }
        // 96 is the room of header and footer. Fitted first, so the sheet keeps the picture's shape.
        let leisten: CGFloat = 96
        let passend = Self.eingepasst(groesse, in: CGSize(width: grenze.width, height: grenze.height - leisten))
        return CGSize(width: max(passend.width + 40, 520), height: max(passend.height + 40 + leisten, 400))
    }

    private func aspekt(_ animation: AnimiertesBild) -> CGFloat {
        let groesse = animation.standbild.size
        guard groesse.width > 0, groesse.height > 0 else { return 4 / 3 }
        return groesse.width / groesse.height
    }

    private var bildIndex: Int {
        guard let id = posten?.id else { return 0 }
        return auswahl.bilder.firstIndex { $0.id == id } ?? 0
    }

    /// One save path for a file and for image bytes: the panel proposes the sender's name, not the temp name.
    private func sichern(_ url: URL) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = MedienName.dateiname(fuer: posten?.name ?? url.lastPathComponent)
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let ziel = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: ziel.path) {
                try FileManager.default.removeItem(at: ziel)
            }
            try FileManager.default.copyItem(at: url, to: ziel)
        } catch {
            sicherFehler = "Die Datei konnte nicht gesichert werden."
        }
    }

    private func sichern(_ daten: Data, name: String) {
        let panel = NSSavePanel()
        if let typ = UTType(filenameExtension: MedienName.endung(fuer: name)) {
            panel.allowedContentTypes = [typ]
        }
        panel.nameFieldStringValue = MedienName.dateiname(fuer: posten?.name ?? name)
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let ziel = panel.url else { return }
        do {
            try daten.write(to: ziel, options: .atomic)
        } catch {
            sicherFehler = "Das Bild konnte nicht gesichert werden."
        }
    }
}

/// Pages the gallery on a two-finger horizontal swipe. It only observes scroll events in this window: a zoomed
/// picture keeps its own panning, vertical scrolling and momentum stay with the content, and nothing is swallowed.
@MainActor
private final class MacWischHelfer {
    /// Set from the viewer; while zoomed the horizontal scroll belongs to the picture.
    var zoom: CGFloat = 1
    var weiter: () -> Void = {}
    var zurueck: () -> Void = {}
    private var summe: CGFloat = 0
    private var monitor: Any?

    func starten() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.pruefe(event) }
            return event
        }
    }

    func beenden() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        summe = 0
    }

    private func pruefe(_ event: NSEvent) {
        guard event.window === NSApp.keyWindow, zoom <= 1.01 else { summe = 0; return }
        let x = event.scrollingDeltaX
        let y = event.scrollingDeltaY
        guard abs(x) > abs(y), abs(x) >= 1 else { summe = 0; return }
        if event.phase == .began { summe = 0 }
        summe += x
        let beendet = event.phase == .ended || event.phase == .cancelled || event.momentumPhase == .began
        guard beendet else { return }
        let gesamt = summe
        summe = 0
        guard abs(gesamt) > 80 else { return }
        // A swipe to the left moves forward, to the right back: the direction of a photo pager.
        if gesamt < 0 { weiter() } else { zurueck() }
    }
}
#endif
