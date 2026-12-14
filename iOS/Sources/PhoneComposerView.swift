import MNCore
import MNGif
import MNMatrix
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Isolated iPhone chat composer: observes `eingabe`, `recorder` and `dictation` without ever touching the timeline.
/// Outside the `TextField` binding it reads only `eingabe.istLeer`, so ordinary typing does not re-evaluate even the
/// composer's own chrome (`GlitchForm`, buttons, attachment pickers).
struct PhoneComposerView: View {
    @Environment(InboxModel.self) private var inbox
    @GlitchFensterAktiv private var fensterAktiv
    let roomID: String
    let conversation: ConversationModel
    let eingabe: Eingabefeld
    let bruecke: PhoneChatBruecke
    let fokusWunsch: Int
    let istVerdeckt: () -> Bool
    let raeumeWeg: () -> Void

    @AppStorage(SmileyWandler.einstellungSchluessel) private var smileysAn = true
    @FocusState private var eingabeFokus: Bool
    @State private var showPlus = false
    @State private var showPhotoPicker = false
    @State private var showFilePicker = false
    @State private var showCamera = false
    @State private var showGIF = false
    @State private var anhangEntwurf: AnhangEntwurf?
    @State private var anhangText = ""
    @State private var gifVorschau: AnhangStart?
    @State private var showKontakt = false
    @State private var showStandort = false
    @State private var showUmfrage = false
    @State private var cameraError: String?
    @State private var photoItem: PhotosPickerItem?
    @State private var recorder = VoiceRecorder()
    @State private var dictation = DictationEngine()
    @State private var micError: String?
    @State private var jitterZaehler = 0

    /// Blank check via `eingabe.istLeer` so keystrokes do not re-run `body` once the field is non-empty.
    private var hatText: Bool { !eingabe.istLeer }

    var body: some View {
        VStack(spacing: 4) {
            BotAntworttastatur(conversation: conversation)
            if let ziel = conversation.bearbeitung {
                BearbeitenLeiste(message: ziel, hinweis: conversation.bearbeitungsHinweis) {
                    conversation.bearbeitenAbbrechen()
                }
                .padding(.leading, 10).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bgElevated))
                .padding(.horizontal, 12)
            }
            if let reply = conversation.replyingTo {
                PhoneAntwortVorschau(message: reply,
                                     hinweis: conversation.antworthinweis) {
                    conversation.replyingTo = nil
                }
            }
            if let fehler = conversation.errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle").font(.caption2).foregroundStyle(Theme.error)
                    Text(fehler).font(.caption2).foregroundStyle(Theme.error).lineLimit(2)
                    Spacer(minLength: 4)
                    Button { conversation.errorMessage = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(Theme.textSecondary)
                        .accessibilityLabel("Hinweis schließen")
                }
                .padding(.horizontal, 14)
                .accessibilityIdentifier("chat.fehler")
            }
            if let micError {
                Text(micError).font(.caption2).foregroundStyle(Theme.error)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14)
            }
            if showPlus, !recorder.isRecording { plusRaster }
            HStack(spacing: 4) {
                if recorder.isRecording {
                    HStack(spacing: 8) {
                        Circle().fill(Theme.error).frame(width: 8, height: 8)
                        Text(mmss(recorder.seconds))
                            .font(.subheadline.monospacedDigit())
                            .lineLimit(1).fixedSize()
                        Spacer(minLength: 4)
                        Button { recorder.cancel() } label: {
                            Image(systemName: "xmark").font(.footnote.bold())
                                .frame(width: 30, height: 30)
                                .background(Circle().fill(Theme.bgBase))
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Verwerfen")
                        Button { sendRecording() } label: {
                            Image(systemName: "arrow.up").font(.footnote.bold())
                                .foregroundStyle(Theme.onAccent)
                                .frame(width: 32, height: 32)
                                .background(Circle().fill(Theme.cyan))
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Senden")
                    }
                    // The 44 pt hit areas of the two buttons carry the bar height the 8 pt padding used to.
                    .padding(.horizontal, 10).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Theme.bgElevated))
                } else {
                    Button { showPlus.toggle() } label: {
                        Image(systemName: showPlus ? "xmark" : "plus").font(.body.bold())
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showPlus ? "Anhangsmenü schließen" : "Anhang und mehr")
                    .accessibilityIdentifier("composer.plus")
                    TextField("Nachricht", text: Bindable(eingabe).text, axis: .vertical)
                        .lineLimit(1...5)
                        .focused($eingabeFokus)
                        .background { PhoneGlitchTippenMelder(eingabe: eingabe, fokus: eingabeFokus) }
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(GlitchForm(stufe: 6, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.bgElevated))
                        .overlay(GlitchForm(stufe: 6, ruhig: RuhigeDarstellung.shared.istAktiv).stroke(eingabeHellKante, lineWidth: 1))
                        .overlay(alignment: .trailing) { PhoneEingabeCursor(eingabe: eingabe) }
                        .accessibilityIdentifier("composer.field")
                        .smileysUmwandeln(Bindable(eingabe).text, aktiv: smileysAn, feldFokussiert: eingabeFokus)
                    if dictation.isDictating {
                        Button(action: toggleDictation) {
                            Image(systemName: "stop.circle.fill").font(.body.bold())
                                .foregroundStyle(Theme.error)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Diktat beenden")
                        .accessibilityIdentifier("composer.dictate")
                    }
                    if hatText || conversation.bearbeitung != nil {
                        Button(action: sende) {
                            Image(systemName: conversation.bearbeitung == nil ? "arrow.up" : "checkmark")
                                .font(.body.bold()).foregroundStyle(Theme.onAccent)
                                .frame(width: 36, height: 36).background(GlitchForm(stufe: 6, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.cyan))
                                .glitchJitter(bei: jitterZaehler)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!hatText)
                        .accessibilityLabel(conversation.bearbeitung == nil ? "Senden" : "Änderung senden")
                        .accessibilityIdentifier("composer.send")
                    } else if !dictation.isDictating {
                        Button(action: kameraOeffnen) {
                            Image(systemName: "camera").font(.body.bold())
                                .foregroundStyle(Theme.textSecondary)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Kamera")
                        .accessibilityIdentifier("composer.camera")
                        // No microphone where the service takes no voice message (`DienstSprachregeln`, #64).
                        if conversation.sprachnachrichtErlaubt {
                            Button(action: toggleRecording) {
                                Image(systemName: "mic").font(.body.bold())
                                    .foregroundStyle(Theme.textSecondary)
                                    .frame(width: 34, height: 34)
                                    .background(Circle().fill(Theme.bgElevated))
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Sprachnachricht")
                            .accessibilityIdentifier("composer.voice")
                        }
                    }
                }
            }
            .padding(.horizontal, 8).padding(.bottom, 8)
        }
        .padding(.top, 6)
        .background(Theme.bgSurface)
        .onChange(of: fokusWunsch) { eingabeFokus = true }
        // Edit mode borrows the field: the draft waits aside and comes back when the edit is sent or cancelled.
        .onChange(of: conversation.bearbeitung?.id) { _, id in
            if id != nil, let ziel = conversation.bearbeitung {
                eingabe.bearbeitungBeginnt(ziel.body)
                eingabeFokus = true
            } else if eingabe.bearbeitungEndet() {
                // A dictation into the edited text is over with the edit, as after a send.
                _ = dictation.stop()
            }
        }
        // Only a running dictation writes: a result after the send or the stop belongs to text that already left.
        .onChange(of: dictation.transcript) { eingabe.diktat(dictation.transcript) }
        .onDisappear {
            // The field keeps what was dictated so far; the cancelled recogniser's empty transcript must not cut it.
            eingabe.diktatAbgebrochen()
            recorder.cancel(); dictation.cancel(); conversation.stopTyping()
        }
        .sheet(isPresented: $showKontakt) {
            KontaktSendenAnsicht { karte in await conversation.sendContact(karte) }
        }
        .sheet(isPresented: $showStandort) {
            StandortSendenAnsicht { punkt, text in await conversation.sendLocation(punkt, beschreibung: text) }
        }
        // A-41: "Standort senden" from a shortcut opens the same sheet, already asking for the position once.
        .kurzbefehlStandort(roomID: conversation.roomID) { punkt, text in
            await conversation.sendLocation(punkt, beschreibung: text)
        }
        .sheet(isPresented: $showUmfrage) {
            UmfrageErstellenAnsicht(netzwerk: conversation.summary?.network ?? .matrix,
                                    bridge: inbox.chatActionFacts(conversation.roomID)?.bridge?.features) { frage, optionen, mehrfach, verdeckt in
                await conversation.createPoll(frage: frage, optionen: optionen, mehrfach: mehrfach, verdeckt: verdeckt)
            }
        }
        .sheet(isPresented: $showGIF, onDismiss: {
            if let vorbereitung = gifVorschau {
                anhangText = vorbereitung.unterschrift
                anhangEntwurf?.freigeben()
                anhangEntwurf = vorbereitung.entwurf
                gifVorschau = nil
            }
        }) {
            // GIPHY is contacted first when this sheet appears, never from ordinary typing.
            GifPickerView(apiKey: GiphyKey.inBundle()) { url in
                guard let kopie = AnhangEntwurf.kopie(url) else { return false }
                gifVorschau = AnhangEntwurf.vorbereiten([kopie], text: eingabe.text, aufraeumen: {
                    try? FileManager.default.removeItem(at: kopie)
                })
                return true
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { url in
                // #31: the sheet waits until the camera has gone, or it misses the keyboard.
                Task {
                    await AnhangDarbietung.warteAufRuhe { showCamera }
                    vorbereiten([url])
                }
            }
        }
        .alert("Kamera", isPresented: Binding(get: { cameraError != nil }, set: { if !$0 { cameraError = nil } })) {
            Button("OK", role: .cancel) { cameraError = nil }
        } message: {
            Text(cameraError ?? "")
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("foto-\(UUID().uuidString).jpg")
                    try? data.write(to: url)
                    // #31: the sheet waits until the photo picker has gone, or it misses the keyboard.
                    await AnhangDarbietung.warteAufRuhe { showPhotoPicker }
                    vorbereiten([url])
                }
                photoItem = nil
            }
        }
        .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            vorbereiten(urls)
        }
        // An edited copy from the viewer or from another chat's „Weiterleiten“ takes the usual preview (#41).
        .bildKopieAnnahme(raum: roomID, verdeckt: istVerdeckt, raeumeWeg: raeumeWeg) { url in
            let start = AnhangEntwurf.vorbereiten([url], text: eingabe.text, aufraeumen: { BildExport.entfernen(url) })
            anhangText = start.unterschrift
            anhangEntwurf?.freigeben()
            anhangEntwurf = start.entwurf
        }
        .sheet(item: $anhangEntwurf) { entwurf in
            AnhangUnterschriftBlatt(entwurf: entwurf, text: $anhangText) { rest, caption in
                // The text as it stood when the send started: anything typed during the upload must survive.
                let gesendet = eingabe.text
                Task {
                    var ergebnisse: [Bool] = []
                    for (index, url) in rest.urls.enumerated() {
                        let erfolg = await inbox.conversation?.sendAttachment(
                            url, caption: AnhangSenden.unterschrift(fuer: index, von: rest.urls.count, caption)) ?? false
                        ergebnisse.append(erfolg)
                    }
                    rest.freigeben()
                    // Cancel keeps the text, a real send empties the composer (AnhangSenden). A signature the user
                    // deleted in the sheet never went out, so it keeps its text (H2). A running dictation ends with
                    // the send, as after Return: its late result belongs to the text that just went out.
                    if AnhangSenden.eingabefeldLeeren(
                        nach: ergebnisse,
                        unterschrift: AnhangSenden.unterschrift(fuer: rest.urls.count - 1, von: rest.urls.count,
                                                                caption),
                        gesendet: gesendet, aktuell: eingabe.text) {
                        if eingabe.gesendet() { _ = dictation.stop() }
                    }
                }
            }
        }
        .task(id: conversation.roomID) {
            // The field saves its draft and reports typing itself (`Eingabefeld`); editing a sent message is no typing
            // signal. No `onChange(of: eingabe.text)` here: reading the text in body re-ran the composer on every key.
            eingabe.beimTippen = { [weak conversation] in conversation?.noteTyping() }
            #if DEBUG
            if ProcessInfo.processInfo.environment["MN_DEBUG_ATTACH_OPTIONS"] == "1" {
                try? await Task.sleep(for: .seconds(2))
                showPlus = true
            }
            if ProcessInfo.processInfo.environment["MN_DEBUG_SEND_IMAGE"] == "1" {
                try? await Task.sleep(for: .seconds(3)) // wait for the timeline to open
                let size = CGSize(width: 600, height: 400)
                let renderer = UIGraphicsImageRenderer(size: size)
                let image = renderer.image { ctx in
                    UIColor.systemTeal.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
                    let text = "Pling Testbild" as NSString
                    text.draw(at: CGPoint(x: 40, y: 180), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 40), .foregroundColor: UIColor.white])
                }
                if let data = image.jpegData(compressionQuality: 0.9) {
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("testbild.jpg")
                    try? data.write(to: url)
                    await conversation.sendAttachment(url)
                }
            }
            // Lab only: a large invented upload (`MN_DEBUG_SEND_MB=12`), so its one bubble can be watched from the
            // outbox row until the confirmation. Invented bytes, the fake homeserver of the lab.
            if let mb = Int(ProcessInfo.processInfo.environment["MN_DEBUG_SEND_MB"] ?? ""), mb > 0 {
                try? await Task.sleep(for: .seconds(3))
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("labor-gross.bin")
                try? Data(repeating: 0x50, count: mb * 1024 * 1024).write(to: url)
                await conversation.sendAttachment(url)
            }
            // Lab only: the same attachment path a selection takes (`vorbereiten`), with an invented file and the
            // text `MN_DEBUG_DRAFT` put into the composer.
            if let pfad = ProcessInfo.processInfo.environment["MN_DEBUG_ANHANG"] {
                try? await Task.sleep(for: .seconds(2))
                vorbereiten([URL(fileURLWithPath: pfad)])
            }
            #endif
        }
    }

    /// Light appearance only: field and grid cells are white there, so they get an edge in the theme's secondary text
    /// color (at least 3:1 against the surface). Dark keeps the theme's own field color untouched.
    private var eingabeHellKante: Color {
        let kante = Theme.textSecondary
        return Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? .clear : UIColor(kante).resolvedColor(with: traits)
        })
    }

    /// What this room's service does with a contact, a place or a poll; the sheet and the composer read one rule.
    private func teilenFaehigkeit(_ art: TeilenArt) -> TeilenFaehigkeit {
        TeilenKatalog.faehigkeit(art, netzwerk: conversation.summary?.network ?? .matrix,
                                 bridge: inbox.chatActionFacts(conversation.roomID)?.bridge?.features)
    }

    private func oeffne(_ art: TeilenArt) {
        switch art {
        case .kontakt: showKontakt = true
        case .standort: showStandort = true
        case .umfrage: showUmfrage = true
        }
    }

    /// Opens the caption field before an attachment leaves. The composer draft is prefilled, so text the user
    /// already typed becomes the caption instead of being lost.
    private func vorbereiten(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let start = AnhangEntwurf.vorbereiten(urls, text: eingabe.text)
        anhangText = start.unterschrift
        anhangEntwurf?.freigeben()
        anhangEntwurf = start.entwurf
    }

    /// Files or images from the pasteboard take the same preview path as every other selection.
    private func einfuegen() {
        let providers = UIPasteboard.general.itemProviders
        guard !providers.isEmpty else { return }
        Task {
            let files = await DroppedFiles.load(providers)
            guard !files.isEmpty else { return }
            let start = AnhangEntwurf.vorbereiten(files.map(\.url), text: eingabe.text, aufraeumen: {
                for file in files { DroppedFiles.finish(file) }
            })
            anhangText = start.unterschrift
            anhangEntwurf?.freigeben()
            anhangEntwurf = start.entwurf
        }
    }

    private func kameraOeffnen() {
        showPlus = false
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            showCamera = true
        } else {
            cameraError = "Kamera ist auf diesem Gerät nicht verfügbar (Simulator)."
        }
    }

    /// The grid above the input row (N-04): every action the paperclip dialog and the button row had, one tap from the plus.
    private var plusRaster: some View {
        let netz = conversation.summary?.network ?? .matrix
        let bridge = inbox.chatActionFacts(conversation.roomID)?.bridge?.features
        let hinweise = TeilenKatalog.hinweise(netzwerk: netz, bridge: bridge)
        func zelle(_ titel: String, _ kennung: String, aktiv: Bool = true,
                   @ViewBuilder symbol: () -> some View) -> some View {
            VStack(spacing: 3) {
                symbol().frame(height: 24)
                Text(titel).font(.caption2).lineLimit(1)
            }
            .foregroundStyle(aktiv ? Theme.textPrimary : Theme.textSecondary.opacity(0.5))
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.bgElevated))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(eingabeHellKante, lineWidth: 1))
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(titel)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier(kennung)
        }
        func knopf(_ titel: String, _ kennung: String, symbol: String, aktiv: Bool = true,
                   aktion: @escaping () -> Void) -> some View {
            Button { showPlus = false; aktion() } label: {
                zelle(titel, kennung, aktiv: aktiv) { Image(systemName: symbol).font(.title3) }
            }
            .buttonStyle(.plain).disabled(!aktiv)
        }
        let ort = teilenFaehigkeit(.standort).senden
        // "Mehr" lists every other kind of `TeilenArt`, so a new case shows up here without a change.
        let mehr = TeilenArt.allCases.filter { $0 != .standort }
        let mehrAktiv = mehr.contains { teilenFaehigkeit($0).senden }
        return VStack(spacing: 4) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                knopf("Kamera", "plus.kamera", symbol: "camera", aktion: kameraOeffnen)
                knopf("Foto", "plus.foto", symbol: "photo") { showPhotoPicker = true }
                knopf("Datei", "plus.datei", symbol: "doc") { showFilePicker = true }
                Button { showPlus = false; showGIF = true } label: {
                    zelle("GIF", "plus.gif") { Image(systemName: "sparkles.rectangle.stack").font(.title3) }
                }
                .buttonStyle(.plain)
                knopf(dictation.isDictating ? "Diktat beenden" : "Diktieren", "plus.diktieren",
                      symbol: dictation.isDictating ? "stop.circle.fill" : "text.bubble", aktion: toggleDictation)
                knopf("Einfügen", "plus.einfuegen", symbol: "doc.on.clipboard") { einfuegen() }
                knopf("Ort", "plus.ort", symbol: TeilenArt.standort.symbol, aktiv: ort) { oeffne(.standort) }
                Menu {
                    ForEach(mehr) { art in
                        Button(art.titel, systemImage: art.symbol) {
                            showPlus = false; oeffne(art)
                        }
                        .disabled(!teilenFaehigkeit(art).senden)
                    }
                } label: {
                    zelle("Mehr", "plus.mehr", aktiv: mehrAktiv) { Image(systemName: "ellipsis").font(.title3) }
                }
                .disabled(!mehrAktiv)
            }
            // A disabled entry keeps its reason visible, the same honesty the Mac menu puts in its help tip.
            if !hinweise.isEmpty {
                Text(hinweise.joined(separator: "\n")).font(.caption2).foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 4)
    }

    private func toggleRecording() {
        if recorder.isRecording { recorder.cancel(); return }
        showPlus = false
        micError = nil
        Task { if await recorder.start() == false { micError = "Mikrofonzugriff nicht erlaubt." } }
    }

    private func sendRecording() {
        showPlus = false
        guard let (url, duration) = recorder.stop() else { return }
        Task { await conversation.sendVoice(url, duration: duration) }
    }

    /// One send for the arrow button and for Return in the field: same conversion, same effect, same model.
    private func sende() {
        showPlus = false
        // Sending counts as a word boundary, exactly like the Mac composer.
        let message = smileysAn ? SmileyWandler.umwandeln(eingabe.text, ende: true).text : eingabe.text
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let ziel = conversation.bearbeitung {
            // Edit mode ends only after a successful edit; the field then gets its draft back through `onChange`.
            // On a failure (window over, refused) the typed text stays in the field with the notice.
            Task { await conversation.bearbeite(ziel, text: message) }
            return
        }
        if eingabe.gesendet() { _ = dictation.stop() }
        let effekt = GlitchSystem.shared.gesendet(fensterLebendig: fensterAktiv)
        bruecke.sendeErwartet = effekt.ankunft
        if effekt.jitter { jitterZaehler += 1 }
        Task { await conversation.send(message) }
    }

    private func toggleDictation() {
        if dictation.isDictating {
            eingabe.diktatEndet(dictation.stop())
            return
        }
        eingabe.diktatBeginnt()
        Task {
            if await dictation.start() == false {
                eingabe.diktatAbgebrochen()
                micError = dictation.errorText
            }
        }
    }

    private func mmss(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Isolated placeholder cursor reading only `eingabe.istLeer` so keystrokes do not re-run the surrounding field chrome.
private struct PhoneEingabeCursor: View {
    let eingabe: Eingabefeld

    var body: some View {
        if eingabe.istLeer {
            GlitchCursor().padding(.trailing, 12).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Isolated observer for `.glitchEingabefeld` so typing does not re-evaluate `PhoneComposerView.body`.
private struct PhoneGlitchTippenMelder: View {
    let eingabe: Eingabefeld
    let fokus: Bool

    var body: some View {
        Color.clear.glitchEingabefeld(fokus: fokus, text: eingabe.text)
    }
}
