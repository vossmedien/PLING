import AVFoundation
import AVKit
import MNCore
import MNMatrix
import MNGif
import MNSummary
import SwiftUI
import Translation

/// Cheap change signal for the row block below: a new row changes the count, a replaced newest row changes the
/// id. Comparing the whole row array in every body pass would cost O(rows) in a chat with 10 000 rows.
private struct ReihenStand: Equatable {
    let anzahl: Int
    let neueste: String?
    /// Delivery order: an older page and a live message change both, and only this signal tells them apart.
    let gelieferteAnzahl: Int
    let neuesteGeliefert: String?
}

/// The chat of the room on screen. It stays alive when the reader switches to another chat: header and composer keep
/// their views and only change their room, and the timeline alone is rebuilt (it carries the identity of its
/// model). Until 13.11.2026 the whole view hung under `.id(roomID)` and was rebuilt in one pass per switch.
///
/// Nothing that belongs to a room is view state here. It lives in the stand of that room (`ChatAnsichtStand`),
/// asked for at the top of the body, so the first picture of a room already shows its own state.
struct ConversationView: View {
    @Environment(AppModel.self) private var model
    let conversation: ConversationModel
    /// Covered warm-up: only the timeline is built. No composer means no draft, no focus, no typing signal and no
    /// playback, so a warm-up cannot touch anything the user sees.
    var nurZeitleiste = false
    @State private var wechsel = ChatRaumWechsel<ChatAnsichtStand>()
    @State private var staffel = Wechselstaffel()

    var body: some View {
        let inbox = model.inbox
        // The chat the frame shows: the one that is open, or for one turn of the main run loop still the one before
        // (`Wechselstaffel`). Everything below belongs to that chat; only the timelines look at the open one.
        // Stages only for the inbox's own open chat: the warm-up and a lab scene show a chat the inbox does not
        // have open, and their timeline must not look there.
        let folgtInbox = !nurZeitleiste && inbox.conversation === conversation
        let rahmen = staffel.rahmen(fuer: conversation, sofort: !folgtInbox)
        let raum = rahmen.roomID
        // The only place that asks for a stand (see `ChatRaumWechsel`). The draft store is not observed.
        let stand = wechsel.stand(fuer: raum) {
            ChatAnsichtStand(chat: ChatRaumStand(raum: raum, entwurf: inbox.draft(for: raum)) {
                inbox.saveDraft($0, for: raum)
            })
        }
        let zeitleiste = Zeitleistenstand.stand(fuer: rahmen)
        ChatRaumAnsicht(conversation: rahmen, nurZeitleiste: nurZeitleiste, folgtInbox: folgtInbox,
                        chat: stand.chat, medien: zeitleiste.medien, fakten: zeitleiste.fakten)
    }
}

/// A chat switch in stages, one per turn of the main run loop (17.11.2026).
///
/// In the installed app a switch between two warm chats built no bubble and still held the main thread for 50 to 62 ms:
/// header and composer took the next room in the same turn that showed its timeline, 34 ms of view update and 17 ms of
/// layout and commit in the window's graph, with no single part above 3 ms (Time Profiler, build 1841). The work
/// cannot be made smaller without building less, so it is spread: the turn of the press shows the timeline, the next
/// one gives header, bars and sheets the room, the one after that the composer (`GestaffelterComposer`). Between two
/// turns the loop handles what the user did meanwhile.
///
/// Until the frame has followed, it shows the chat before, with that chat's stand: nothing of the new room is written
/// through the old one. The keyboard leaves the old chat's field with the press (`ZeitleistenStapelAnsicht.zeige`),
/// so a key of that gap reaches no chat, as it did in the one turn the new field used to wait for the keyboard.
///
/// No stages where they would show: a chat opened by a key (the next key may follow at once and needs its field), a
/// status feed on either side (another view takes the timeline's place), the same room with another model (a found
/// message), and the first chat of this view.
@MainActor @Observable
final class Wechselstaffel {
    /// `defaults write org.example.pling messingno.messung.ohneStaffel -bool true` turns the stages and the
    /// timeline's slices off (`Zeitleistenscheibe`), so `Scripts/perf/chatwechsel-app.sh --ohne-staffel` measures
    /// before and after on the same installed build. Read at every switch.
    static let ohneSchalter = "messingno.messung.ohneStaffel"
    static var aus: Bool { UserDefaults.standard.bool(forKey: ohneSchalter) }

    /// Bumped when the frame follows; the chat view's body reads it.
    private var stufe = 0
    @ObservationIgnored private var gezeigt: ConversationModel?
    @ObservationIgnored private var ziel: ConversationModel?
    @ObservationIgnored private var geplant = false

    /// The chat the frame shows now. Called while the chat view's body runs.
    func rahmen(fuer offen: ConversationModel, sofort: Bool) -> ConversationModel {
        _ = stufe
        ziel = offen
        guard let alt = gezeigt, alt !== offen else {
            gezeigt = offen
            return offen
        }
        guard !sofort, !Self.aus, !NaechsteRunde.tasteLaeuft, alt.roomID != offen.roomID,
              alt.summary?.isStatusFeed != true, offen.summary?.isStatusFeed != true else {
            gezeigt = offen
            return offen
        }
        if !geplant {
            geplant = true
            NaechsteRunde.danach { [weak self] in
                guard let self else { return }
                self.geplant = false
                self.gezeigt = self.ziel
                self.stufe += 1
            }
        }
        return alt
    }
}

/// What the app adds to a room's stand: objects of app types, new with every room like the stand itself.
@MainActor
final class ChatAnsichtStand: Raumgebunden {
    let chat: ChatRaumStand

    init(chat: ChatRaumStand) { self.chat = chat }

    var raum: String { chat.raum }
    func verlassen() { chat.verlassen() }
}

/// The chat view itself, for the room and the stand it is given.
private struct ChatRaumAnsicht: View {
    @Environment(AppModel.self) private var model
    let conversation: ConversationModel
    let nurZeitleiste: Bool
    /// The chat view shows the inbox's open chat, so its timelines may be one turn ahead of it (`Wechselstaffel`).
    let folgtInbox: Bool
    /// This room's state: the field with its draft (a drop, a paste or a picker takes its text over as the caption
    /// of the attachment sheet), the sheets, the search and the summary.
    @Bindable var chat: ChatRaumStand
    let medien: MedienAuswahl
    let fakten: ChatFaktenStand
    /// The pointer's state, not the room's.
    @State private var dateiUeberChat = false
    @FocusState private var searchFocused: Bool
    private var eingabe: Eingabefeld { chat.eingabe }

    var body: some View {
        #if DEBUG
        let _ = SyncLaborZaehler.zaehle("konversation")
        #endif
        let _ = Chatwechselmessung.koerper("konversation")
        let _ = Chatwechselmessung.schritt("rahmen", raum: conversation.roomID)
        VStack(spacing: 0) {
            header
            if let appHinweis = chat.appHinweis {
                OriginalAppHinweisLeiste(text: appHinweis) { chat.appHinweis = nil }
            }
            if chat.showSearch { searchBar }
            if let notice = conversation.summary?.removalNotice {
                HStack(spacing: 6) {
                    Image(systemName: "person.crop.circle.badge.minus")
                    Text(notice)
                        .font(.system(size: 11))
                    if conversation.summary?.successorRoomID != nil {
                        Button("Zum neuen Raum") { model.inbox.openSuccessor(of: conversation.roomID) }
                            .buttonStyle(.borderless)
                            .font(.system(size: 11, weight: .semibold))
                            .accessibilityIdentifier("chat.nachfolger")
                    }
                }
                .foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 6)
                .background(Theme.bgSurface)
                .accessibilityIdentifier("chat.entfernt")
            }
            if conversation.summary?.isStatusFeed == true {
                // Its opening position is view state of one feed.
                StoryFeedView(conversation: conversation)
                    .id(conversation.roomID)
                    .environment(medien)
                    .environment(fakten)
            } else {
                if conversation.summary?.isImported == true {
                    HStack(spacing: 6) {
                        Image(systemName: "clock.arrow.circlepath")
                        Text("Importierter Verlauf – Uhrzeiten stammen aus dem Brücken-Import und können vom Original abweichen.")
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 6)
                    .background(Theme.bgSurface)
                }
                VStack(spacing: 0) {
                    // Every chat and every focused timeline has its own model: the timeline's scroll state must not
                    // survive it, the composer must. The model is the identity a chat switch changes; warm chats
                    // keep theirs behind the open one (`WarmeZeitleisten`).
                    WarmeZeitleisten(rahmen: conversation, chat: chat, nurZeitleiste: nurZeitleiste,
                                     folgtInbox: folgtInbox, einfuegen: fuegeEin)
                    if !nurZeitleiste, conversation.summary?.removalNotice == nil {
                        BotAntworttastatur(conversation: conversation)
                        GestaffelterComposer(conversation: conversation, chat: chat, sofort: !folgtInbox)
                    }
                }
                .onDrop(of: DroppedFiles.types, isTargeted: $dateiUeberChat) { providers in
                    Task {
                        let files = await DroppedFiles.load(providers)
                        if files.isEmpty { conversation.errorMessage = "Das lässt sich nicht als Anhang senden." }
                        guard !files.isEmpty else { return }
                        uebernimmAnhang(files.map(\.url)) { for file in files { DroppedFiles.finish(file) } }
                    }
                    return true
                }
                .overlay { if dateiUeberChat { DropHinweis() } }
            }
        }
        .background(Theme.bgBase)
        // The viewer and the action facts are not in the surroundings of the whole chat view: they change with the
        // room, and a change above the timelines would reach every row of the open one at each switch
        // (`ZeitleistenStapel`). Each timeline hangs its own; the feed and the gallery get them where they are built.
        .task(id: conversation.roomID) { fakten.verfolge(inbox: model.inbox, roomID: conversation.roomID) }
        // The viewer hangs on the chat, not on a row: it stays closable when the row scrolls away.
        .background {
            Color.clear.sheet(isPresented: Binding(get: { medien.istOffen },
                                                   set: { offen in if !offen { medien.schliessen() } }),
                              onDismiss: { BildKopieUebergabe.shared.praesentationZu() }) {
                MedienBetrachterMac(auswahl: medien)
            }
        }
        .onDisappear { if !nurZeitleiste { Sprachwiedergabe.shared.beenden() } }
        // The view stays for the next chat; what its end did for the chat it leaves happens here.
        .onChange(of: conversation.roomID) { if !nurZeitleiste { Sprachwiedergabe.shared.beenden() } }
        .sheet(isPresented: $chat.showGallery, onDismiss: { BildKopieUebergabe.shared.praesentationZu() }) {
            MediaGalleryView(conversation: conversation)
                .environment(medien)
                .environment(fakten)
        }
        .sheet(isPresented: $chat.showProfile) {
            ProfileSheet(summary: conversation.summary, roomID: conversation.roomID)
        }
        // An edited copy from the viewer or from another chat's „Weiterleiten“ takes the usual preview (#41).
        .bildKopieAnnahme(raum: conversation.roomID, verdeckt: { chat.showGallery },
                          raeumeWeg: { chat.showGallery = false }) { url in
            uebernimmAnhang([url], aufraeumen: { BildExport.entfernen(url) })
        }
        .sheet(item: $chat.anhangEntwurf) { entwurf in
            AnhangUnterschriftBlatt(entwurf: entwurf, text: $chat.anhangText) { rest, caption in
                // The text as it stood when the send started: anything the user types during the upload is newer
                // and must survive the completion (review P1).
                let gesendet = eingabe.text
                Task {
                    var ergebnisse: [Bool] = []
                    for (index, url) in rest.urls.enumerated() {
                        ergebnisse.append(await conversation.sendAttachment(
                            url, caption: AnhangSenden.unterschrift(fuer: index, von: rest.urls.count, caption)))
                    }
                    rest.freigeben()
                    // Only a real send empties the composer; a failed upload keeps the text (AnhangSenden).
                    if AnhangSenden.eingabefeldLeeren(
                        nach: ergebnisse,
                        unterschrift: AnhangSenden.unterschrift(fuer: rest.urls.count - 1, von: rest.urls.count,
                                                                caption),
                        gesendet: gesendet, aktuell: eingabe.text) { eingabe.gesendet() }
                }
            }
        }
        .onPasteCommand(of: DroppedFiles.types, perform: fuegeEin)
        .task(id: conversation.roomID) {
            // An edit left open in an earlier visit must not take the draft as its new text.
            conversation.bearbeitenAbbrechen()
            // The field already holds the room's draft: its stand opened it (`ChatRaumStand`).
            #if DEBUG
            if let draft = ProcessInfo.processInfo.environment["MN_DEBUG_DRAFT"] { eingabe.text = draft }
            // Lab only: runs the same attachment path a drop takes (`uebernimmAnhang`), with an invented file.
            if let pfad = ProcessInfo.processInfo.environment["MN_DEBUG_ANHANG"] {
                try? await Task.sleep(for: .seconds(2.0))
                uebernimmAnhang([URL(fileURLWithPath: pfad)])
            }
            if ProcessInfo.processInfo.environment["MN_DEBUG_SUMMARY_OPEN"] == "1" {
                try? await Task.sleep(for: .seconds(1.5))
                loadSummary()
            }
            if let path = ProcessInfo.processInfo.environment["MN_DEBUG_TRANSCRIBE_FILE"] {
                do {
                    let text = try await OnDeviceAI.transcribe(fileURL: URL(fileURLWithPath: path))
                    FileHandle.standardError.write(Data("MNSPEECH ok: \(text)\n".utf8))
                } catch {
                    FileHandle.standardError.write(Data("MNSPEECH error: \(error.localizedDescription)\n".utf8))
                }
            }
            if let text = ProcessInfo.processInfo.environment["MN_DEBUG_FORWARD"] {
                try? await Task.sleep(for: .seconds(2))
                _ = await model.inbox.forwardText(text, toRoomID: conversation.roomID)
            }
            if let body = ProcessInfo.processInfo.environment["MN_DEBUG_BOOKMARK"] {
                try? await Task.sleep(for: .seconds(2))
                if let message = conversation.rows.compactMap({ row -> ChatMessage? in
                    if case .message(let m) = row, m.body.contains(body) { return m }
                    return nil
                }).first {
                    model.inbox.toggleBookmark(message, roomID: conversation.roomID,
                                               roomName: conversation.summary?.name ?? "")
                }
            }
            #endif
        }
    }

    /// A paste of files or pictures, from the chat view's own keys and from a timeline that holds the keyboard
    /// (`ZeitleistenStapelAnsicht.paste`).
    private func fuegeEin(_ providers: [NSItemProvider]) {
        Task {
            let files = await DroppedFiles.load(providers)
            guard !files.isEmpty else { return }
            uebernimmAnhang(files.map(\.url)) { for file in files { DroppedFiles.finish(file) } }
        }
    }

    /// Every way an attachment reaches this chat's draft goes through here: a drop, a paste and (lab only) the
    /// synthetic run. The typed text becomes the caption of the sheet; the composer keeps it until a real send.
    private func uebernimmAnhang(_ urls: [URL], aufraeumen: @escaping () -> Void = {}) {
        guard !urls.isEmpty else { return }
        let start = AnhangEntwurf.vorbereiten(urls, text: eingabe.text, aufraeumen: aufraeumen)
        // The files finished loading after the reader moved on: no sheet will show them, so they go back at once.
        guard !chat.istVerlassen else { return start.entwurf.freigeben() }
        chat.anhangText = start.unterschrift
        chat.anhangEntwurf?.freigeben()
        chat.anhangEntwurf = start.entwurf
    }

    private var typingNames: String {
        conversation.typingUsers.prefix(2).map { conversation.name(for: $0) }.joined(separator: ", ")
    }

    /// Local search inside this chat: server-side search cannot read end-to-bridge encrypted rooms.
    private var searchBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                TextField("In diesem Chat suchen …", text: $chat.searchText)
                    .textFieldStyle(.plain).font(.system(size: 13))
                    .focused($searchFocused)
                    .glitchEingabefeld(fokus: searchFocused, text: chat.searchText)
                    .accessibilityIdentifier("chat.search.field")
                if chat.searching { ProgressView().controlSize(.mini) }
                Button { chat.showSearch = false; chat.searchText = ""; chat.searchHits = [] } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain).foregroundStyle(Theme.textSecondary)
                .accessibilityLabel("Suche schließen")
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            if !chat.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if chat.searchHits.isEmpty && !chat.searching {
                    Text("Keine Treffer in den geladenen Nachrichten.")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.bottom, 8)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(chat.searchHits) { message in
                                Button { jump(to: message) } label: {
                                    HStack(alignment: .top, spacing: 8) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(message.senderName)
                                                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.cyan)
                                                Text(message.anzeigezeit.formatted(date: .abbreviated, time: .shortened))
                                                    .font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                                            }
                                            Text(message.body)
                                                .font(.system(size: 12)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 14).padding(.vertical, 6)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 220)
                }
            }
        }
        .background(Theme.bgSurface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
        .task(id: chat.searchText) {
            let term = chat.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard term.count >= 2 else { chat.searchHits = []; return }
            chat.searching = true
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            chat.searchHits = conversation.searchLoaded(term)
            chat.searching = false
        }
    }

    private func jump(to message: ChatMessage) {
        guard let eventID = message.eventID else { return }
        chat.showSearch = false
        model.inbox.selectRoom(id: conversation.roomID, focusEventID: eventID)
    }

    private var header: some View {
        // The room row and the typing names are read inside `GewaehlterRaumKopf`'s own body: a sync update of any
        // chat replaces `inbox.rooms`, and read here it re-ran this whole view with the composer for every update.
        GewaehlterRaumKopf(raum: conversation.roomID) { room in
        HStack(spacing: 10) {
            Button { chat.showProfile = true } label: {
                HStack(spacing: 10) {
                    // The picture is view state of the avatar; kept across a switch it showed the last chat's face.
                    RoomAvatar(roomID: conversation.roomID, name: room?.name ?? "?", size: 34)
                        .id(conversation.roomID)
                    VStack(alignment: .leading, spacing: 1) {
                GlitchTitel(room?.name ?? "").font(.system(size: 18, weight: .bold, design: .monospaced)).lineLimit(1)
                HStack(spacing: 4) {
                    if conversation.typingUsers.isEmpty {
                        Text(room?.network.displayName ?? "")
                        if room?.isEncrypted == true { Image(systemName: "lock.fill").imageScale(.small).accessibilityLabel("verschlüsselt") }
                    } else {
                        Text("\(typingNames) schreibt …").foregroundStyle(Theme.cyan)
                    }
                }
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat.profile")
            Spacer()
            HStack(spacing: 10) {
            if let room, OriginalAppMenu.sichtbar(room: room) {
                OriginalAppMenu(room: room, hinweis: $chat.appHinweis)
            }
            if let room {
                Menu {
                    ChatAktionMenu(inbox: model.inbox, room: room)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .frame(width: 34)
                .help("Chat-Aktionen")
                .accessibilityLabel("Chat-Aktionen")
                .accessibilityIdentifier("chat.aktionen")
            }
            Button { chat.showGallery = true } label: { Image(systemName: "photo.on.rectangle") }
                .buttonStyle(PillButtonStyle()).frame(width: 34)
                .help("Mediengalerie")
                .accessibilityLabel("Mediengalerie")
                .accessibilityIdentifier("chat.gallery")
            Button { chat.showSearch.toggle(); if chat.showSearch { searchFocused = true } } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(PillButtonStyle())
            .frame(width: 34)
            .help("In diesem Chat suchen")
            .accessibilityLabel("Im Chat suchen")
            .accessibilityIdentifier("chat.search")
            Button { loadSummary() } label: {
                Label(AppText.overview(overviewLanguage), systemImage: "list.bullet.rectangle")
            }
            .buttonStyle(PillButtonStyle())
            .help(AppText.help(overviewLanguage))
            .accessibilityIdentifier("conversation.summarize")
            .popover(isPresented: $chat.showSummary, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Label(AppText.overview(overviewLanguage), systemImage: "list.bullet.rectangle").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.cyan)
                    if chat.summarizing {
                        HStack { ProgressView().controlSize(.small); Text(AppText.loading(overviewLanguage)).foregroundStyle(Theme.textSecondary) }
                    } else if let chatOverview = chat.chatOverview {
                        ChatOverviewContent(overview: chatOverview)
                    }
                }
                .padding(16).frame(width: 520)
            }
            }
            // The tile mass runs behind the buttons; this plate keeps their icons readable on it.
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(GlitchForm(stufe: 4, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.bgSurface))
        }
        .padding(.horizontal, 18)
        .frame(height: 62)
        .themeKopfInhalt()
        .background { GlitchKopfband(freiLinks: 320, samen: 405, teile: 22) }
        .clipped()
        }
    }
    /// The chat language drives the chrome exactly like the section titles.
    private var overviewLanguage: SummaryLanguage {
        chat.chatOverview?.language ?? conversation.overviewLanguage
    }

    private func loadSummary() {
        chat.showSummary = true
        guard !chat.summarizing else { return }
        chat.summarizing = true
        Task {
            // Snapshot on the main actor, fingerprint and overview off it.
            let request = await ChatSummaryRequest.make(conversation: conversation, roomID: conversation.roomID)
            if let request, chat.chatOverview == nil || chat.summaryBasis != request.basis {
                chat.chatOverview = request.overview
                chat.summaryBasis = request.basis
            }
            chat.summarizing = false
        }
    }

}

extension Notification.Name {
    /// A chat row was chosen: the composer takes the keyboard.
    static let composerFokus = Notification.Name("messingno.composerFokus")
}

/// The room a view shows, as a value to watch: its change hands the view the model and the stand it showed before.
/// A jump inside one chat (a search hit replaces the model) keeps the stand and is no change.
private struct RaumMarke: Equatable {
    let modell: ConversationModel
    let stand: ChatRaumStand
    static func == (links: RaumMarke, rechts: RaumMarke) -> Bool { links.stand === rechts.stand }
}

/// The composer, one turn of the main run loop behind the frame around it (`Wechselstaffel`): the frame's turn gives
/// header, bars and sheets the next room, this one the composer with its new field. Until then it stays the composer
/// of the chat before, with that chat's stand. The same room with another model (a found message) and the first
/// composer of a chat view are not held back.
private struct GestaffelterComposer: View {
    let conversation: ConversationModel
    let chat: ChatRaumStand
    /// No stage: the chat view shows a chat the inbox does not have open, and its frame followed at once.
    let sofort: Bool
    @State private var folge = Composerfolge()

    var body: some View {
        let marke = folge.marke(fuer: RaumMarke(modell: conversation, stand: chat), sofort: sofort)
        Composer(conversation: marke.modell, chat: marke.stand)
    }
}

@MainActor @Observable
private final class Composerfolge {
    private var stufe = 0
    @ObservationIgnored private var gezeigt: RaumMarke?
    @ObservationIgnored private var ziel: RaumMarke?
    @ObservationIgnored private var geplant = false

    /// What the composer shows now. Called while the body runs.
    func marke(fuer neu: RaumMarke, sofort: Bool) -> RaumMarke {
        _ = stufe
        ziel = neu
        guard let alt = gezeigt, alt != neu, !sofort, !Wechselstaffel.aus, !NaechsteRunde.tasteLaeuft else {
            gezeigt = neu
            return neu
        }
        if !geplant {
            geplant = true
            NaechsteRunde.danach { [weak self] in
                guard let self else { return }
                self.geplant = false
                self.gezeigt = self.ziel
                self.stufe += 1
            }
        }
        return alt
    }
}

/// Reads the open chat's row in its own body, so only the header follows `inbox.rooms` (every sync update of any chat
/// replaces it) and not the timeline and composer around it.
///
/// It reads the row of the room the frame shows, not the selected one: for one turn after a switch the frame is still
/// the chat before (`Wechselstaffel`), and the selection would give its header the next chat's name a turn early.
private struct GewaehlterRaumKopf<Inhalt: View>: View {
    @Environment(AppModel.self) private var model
    let raum: String
    @ViewBuilder let inhalt: (RoomSummary?) -> Inhalt
    var body: some View { inhalt(model.inbox.rooms.first { $0.id == raum }) }
}

/// The open chat's timeline and the warm chats behind it (`WarmeChats`). Every timeline lives in a hosting view of its
/// own (`ZeitleistenStapel`), so it keeps its built rows and its scroll position while it waits behind the open one,
/// and a switch to a warm chat builds nothing. The background behind all of them is drawn once, here.
private struct WarmeZeitleisten: View {
    @Environment(AppModel.self) private var model
    /// The chat the frame around the timelines shows, with its stand. For one turn after a switch that is still the
    /// chat before (`Wechselstaffel`).
    let rahmen: ConversationModel
    let chat: ChatRaumStand
    let nurZeitleiste: Bool
    let folgtInbox: Bool
    let einfuegen: ([NSItemProvider]) -> Void

    var body: some View {
        // The open chat is read here and not handed in: its timeline comes forward in the turn of the press, and
        // nothing else of the chat view runs in that turn. A status feed has no timeline; the frame shows the
        // feed's own view in the same turn.
        let offen = folgtInbox ? model.inbox.conversation.flatMap { $0.summary?.isStatusFeed == true ? nil : $0 } ?? rahmen
            : rahmen
        let warme = nurZeitleiste ? [] : model.inbox.warmeChats.filter { warm in
            warm !== offen && !warm.istAbgebrochen && warm.summary?.isStatusFeed != true
        }
        // The stand belongs to the frame's room: a timeline that is ahead of the frame gets it when the frame follows.
        ZeitleistenStapel(offen: offen, warme: warme, chat: offen.roomID == chat.raum ? chat : nil, einfuegen: einfuegen)
            .background { ChatZeitleisteGrund() }
            // A switch to a warm chat changes no row, so the timeline's own handlers stay silent: the switch is drawn here.
            .onChange(of: ObjectIdentifier(offen), initial: true) {
                if !offen.rows.isEmpty { Chatwechselmessung.bildMitZeilen(raum: offen.roomID) }
                // A viewer left open in a chat that went to the back does not come back by itself with it.
                for warm in model.inbox.warmeChats where warm !== offen {
                    let medien = Zeitleistenstand.stand(fuer: warm).medien
                    if medien.istOffen { medien.schliessen() }
                }
            }
    }
}

/// One hosting view per timeline, the open one shown and the warm ones hidden (17.11.2026).
///
/// Until then all of them were rows of one `ZStack` in the window's view graph, the warm ones at opacity 0. A switch
/// between two warm chats ran no bubble body, and still held the main thread for 250 to 300 ms in the installed app:
/// SwiftUI walked every built bubble of every warm chat for the keyboard focus (each bubble is focusable), for the
/// accessibility tree, for the key view loop and for the changed environment. A hidden AppKit view is none of that:
/// it takes no hit, no key view and no accessibility, and its own graph is not looked at when another one changes.
private struct ZeitleistenStapel: NSViewRepresentable {
    let offen: ConversationModel
    let warme: [ConversationModel]
    let chat: ChatRaumStand?
    let einfuegen: ([NSItemProvider]) -> Void

    func makeNSView(context: Context) -> ZeitleistenStapelAnsicht { ZeitleistenStapelAnsicht() }

    func updateNSView(_ ansicht: ZeitleistenStapelAnsicht, context: Context) {
        ansicht.einfuegen = einfuegen
        ansicht.zeige(offen: offen, warme: warme, chat: chat, umgebung: context.environment)
    }
}

final class ZeitleistenStapelAnsicht: NSView {
    private struct Blatt {
        let ansicht: NSHostingView<GehosteteZeitleiste>
        let lage: Zeitleistenlage
    }

    /// After the switch itself and after the stages behind it (`Wechselstaffel`, `Zeitleistenscheibe`).
    private static let abbauNach: DispatchTimeInterval = .milliseconds(700)

    /// Keyed by the model, which the leaf's root view keeps alive: an identifier cannot come back for another model.
    private var blaetter: [ObjectIdentifier: Blatt] = [:]
    /// The timelines the last update wanted: the open one and the warm ones. Any other leaf is hidden and waits for
    /// its removal (`raeumeAuf`).
    private var bleibt: Set<ObjectIdentifier> = []
    private var raeumtAuf = false
    /// Where a paste goes while a bubble holds the keyboard (`paste`).
    fileprivate var einfuegen: (([NSItemProvider]) -> Void)?

    /// Shows the timeline of `offen` and keeps the ones of `warme` hidden. A warm chat without a leaf gets none
    /// here: it is built when it is opened, not behind the open chat's back.
    fileprivate func zeige(offen: ConversationModel, warme: [ConversationModel], chat: ChatRaumStand?,
                           umgebung: EnvironmentValues) {
        let vorne = ObjectIdentifier(offen)
        bleibt = Set(warme.map { ObjectIdentifier($0) }).union([vorne])
        // No stand: this timeline is a turn ahead of the frame, which still shows the chat before with its field
        // (`Wechselstaffel`). That field gives the keyboard up now, in this stack's own window: a key of the turns
        // until the new field takes it must not be typed into the old chat.
        if chat == nil, let fenster = window, let editor = fenster.firstResponder as? NSTextView, editor.isFieldEditor {
            fenster.makeFirstResponder(nil)
        }
        for (kennung, blatt) in blaetter where kennung != vorne && blatt.lage.vorne {
            gibFokusAb(blatt)
            blatt.lage.zurueck()
            blatt.ansicht.isHidden = true
        }
        // A timeline that is no longer wanted is hidden by now. Taking its view apart is not part of the switch:
        // in the installed app that cost 12 ms of the turn that opened a chat beyond the warm ones (Time Profiler,
        // build 1841, 17.11.2026). It goes once the switch has drawn.
        if Wechselstaffel.aus {
            // The path before, for the comparison on the same build: removed inside the switch.
            for (kennung, blatt) in blaetter where !bleibt.contains(kennung) {
                blatt.ansicht.removeFromSuperview()
                blaetter[kennung] = nil
            }
        } else if !raeumtAuf, blaetter.keys.contains(where: { !bleibt.contains($0) }) {
            raeumtAuf = true
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.abbauNach) { [weak self] in
                MainActor.assumeIsolated { self?.raeumeAuf() }
            }
        }
        if let blatt = blaetter[vorne] {
            blatt.lage.nachVorn(chat: chat, umgebung: umgebung)
            blatt.ansicht.isHidden = false
        } else {
            let lage = Zeitleistenlage(chat: chat, umgebung: umgebung)
            let ansicht = NSHostingView(rootView: GehosteteZeitleiste(conversation: offen, lage: lage))
            // The stack gives the size; the timeline asks for none and sets no constraints on the window.
            ansicht.sizingOptions = []
            ansicht.safeAreaRegions = []
            ansicht.frame = bounds
            ansicht.autoresizingMask = [.width, .height]
            addSubview(ansicht)
            blaetter[vorne] = Blatt(ansicht: ansicht, lage: lage)
        }
    }

    /// Removes one timeline that is no longer wanted, and comes back for the next: one view per turn, so a quick
    /// series of switches does not end in one long removal.
    private func raeumeAuf() {
        raeumtAuf = false
        guard let kennung = blaetter.keys.first(where: { !bleibt.contains($0) }), let blatt = blaetter[kennung]
        else { return }
        blatt.ansicht.removeFromSuperview()
        blaetter[kennung] = nil
        guard blaetter.keys.contains(where: { !bleibt.contains($0) }) else { return }
        raeumtAuf = true
        NaechsteRunde.danach { [weak self] in self?.raeumeAuf() }
    }

    /// AppKit would hand the keyboard of a view that hides to its next key view, wherever that is. The window keeps
    /// it instead, and the composer takes it as on every switch.
    private func gibFokusAb(_ blatt: Blatt) {
        guard let fenster = window, let erster = fenster.firstResponder as? NSView,
              erster.isDescendant(of: blatt.ansicht) else { return }
        fenster.makeFirstResponder(nil)
    }

    /// Cmd+V while a bubble holds the keyboard. The bubble's hosting view is the first responder then, and the chat
    /// view's `onPasteCommand` only hears the keys of its own graph: without this the paste went nowhere (nested
    /// rebuild, 17.11.2026). The stack is the next responder of every timeline and hands the paste on.
    @objc func paste(_ sender: Any?) {
        let anbieter = Self.anbieter(.general)
        if !anbieter.isEmpty { einfuegen?(anbieter) }
    }

    /// One provider per item on the pasteboard, as `onPasteCommand` hands them over: a file as its link, anything
    /// else as the first of its forms an attachment can take.
    private static func anbieter(_ ablage: NSPasteboard) -> [NSItemProvider] {
        (ablage.pasteboardItems ?? []).compactMap { eintrag in
            if let text = eintrag.string(forType: .fileURL), let link = URL(string: text), link.isFileURL {
                return NSItemProvider(object: link as NSURL)
            }
            let form = eintrag.types.first { form in
                UTType(form.rawValue).map { art in DroppedFiles.types.contains { art.conforms(to: $0) } } ?? false
            }
            guard let form, let daten = eintrag.data(forType: form) else { return nil }
            let anbieter = NSItemProvider()
            anbieter.registerDataRepresentation(forTypeIdentifier: form.rawValue, visibility: .all) { fertig in
                fertig(daten, nil)
                return nil
            }
            return anbieter
        }
    }
}

extension ZeitleistenStapelAnsicht: NSMenuItemValidation {
    /// „Einsetzen“ is only on offer when the pasteboard holds something an attachment can take.
    func validateMenuItem(_ eintrag: NSMenuItem) -> Bool {
        eintrag.action != #selector(paste(_:))
            || NSPasteboard.general.canReadItem(withDataConformingToTypes: DroppedFiles.types.map(\.identifier))
    }
}

/// What a hosted timeline hears from the chat view around it. A switch must not run the timeline again, so only two
/// things here are observed, `umgebung` and `ruht`, and both reach every row of the timeline through its
/// surroundings. That walk is not part of the turn that shows the chat: a timeline that comes forward or goes back
/// gets both a moment later (`nachlauf`), in one pass.
@MainActor
@Observable
final class Zeitleistenlage {
    /// After the switch itself: long enough that its turn of the main run loop has ended, short enough that a GIF
    /// of the chat that came forward starts without a visible wait.
    static let nachlauf: DispatchTimeInterval = .milliseconds(150)

    /// Whether this is the open chat's timeline, and then the room's stand. Read in handlers only. The stand follows
    /// one turn behind a switch (`Wechselstaffel`); until then there is none.
    @ObservationIgnored private(set) var vorne = true
    @ObservationIgnored private(set) var chat: ChatRaumStand?
    /// The timeline's GIFs and typing dots stand still (`zeitleisteRuht`). Follows `vorne`.
    private(set) var ruht = false
    /// The chat view's surroundings. A warm timeline keeps the ones it had and gets the current ones on its way
    /// forward.
    private(set) var umgebung: EnvironmentValues
    /// The surroundings the chat view has now; `umgebung` follows. Not observed: the stack compares inside its own
    /// update, and a read of the observed ones there made that update depend on what it writes, without end.
    @ObservationIgnored private var aktuelleUmgebung: EnvironmentValues
    @ObservationIgnored private var umgebungOffen = false

    init(chat: ChatRaumStand?, umgebung: EnvironmentValues) {
        self.chat = chat
        self.umgebung = umgebung
        aktuelleUmgebung = umgebung
    }

    func nachVorn(chat neu: ChatRaumStand?, umgebung neueUmgebung: EnvironmentValues) {
        // The frame follows a timeline that came forward a turn ago (`Wechselstaffel`): it brings the room's stand
        // and its own surroundings. Those wait like the ones of a timeline that comes forward, also for a timeline
        // that was built in that turn; written at once they would walk its rows in the frame's turn.
        let kommt = !vorne || (chat == nil && neu != nil)
        chat = neu
        vorne = true
        if !Self.dieselbe(aktuelleUmgebung, neueUmgebung) {
            // Light and dark must never show the old picture, not even for a moment. Surroundings that still wait
            // keep waiting when other ones arrive.
            let sofort = !(kommt || umgebungOffen) || aktuelleUmgebung.colorScheme != neueUmgebung.colorScheme
                || aktuelleUmgebung.colorSchemeContrast != neueUmgebung.colorSchemeContrast
            aktuelleUmgebung = neueUmgebung
            umgebungOffen = !sofort
            if sofort { setzeUmgebung() }
        }
        if kommt { gleicheSpaeterAb() }
    }

    func zurueck() {
        chat = nil
        guard vorne else { return }
        vorne = false
        gleicheSpaeterAb()
    }

    private func setzeUmgebung() {
        umgebungOffen = false
        umgebung = aktuelleUmgebung
        Chatwechselmessung.koerper("umgebung")
    }

    private func gleicheSpaeterAb() {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.nachlauf) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.umgebungOffen { self.setzeUmgebung() }
                if self.ruht == self.vorne { self.ruht = !self.vorne }
            }
        }
    }

    /// Whether both are the same surroundings. They have no equality, and writing unchanged ones would still walk
    /// every row of the timeline, so this asks for the identity of the list behind them. `aktuelleUmgebung` keeps
    /// its list alive, so an identity cannot come back for another list. If SwiftUI ever names its storage
    /// differently, nothing is found, they count as different and only that walk is paid.
    private static func dieselbe(_ links: EnvironmentValues, _ rechts: EnvironmentValues) -> Bool {
        guard let a = liste(links), let b = liste(rechts) else { return false }
        return a == b
    }

    private static func liste(_ umgebung: EnvironmentValues) -> ObjectIdentifier? {
        guard let werte = Mirror(reflecting: umgebung).children.first(where: { $0.label == "_plist" })?.value,
              let elemente = Mirror(reflecting: werte).children.first(where: { $0.label == "elements" })?.value
        else { return nil }
        let spiegel = Mirror(reflecting: elemente)
        guard spiegel.displayStyle == .optional, let erstes = spiegel.children.first?.value,
              type(of: erstes) is AnyClass else { return nil }
        return ObjectIdentifier(erstes as AnyObject)
    }
}

/// The root of a timeline's hosting view. A hosting view starts with the system's surroundings only; the chat view's
/// (the app model, the theme's font, the accent, the link handler) come in whole, and over them the timeline's own.
struct GehosteteZeitleiste: View {
    let conversation: ConversationModel
    let lage: Zeitleistenlage

    var body: some View {
        let stand = Zeitleistenstand.stand(fuer: conversation)
        TimelineView(conversation: conversation, lage: lage)
            .environment(stand.medien)
            .environment(stand.fakten)
            .environment(\.zeitleisteRuht, lage.ruht)
            .environment(\.self, lage.umgebung)
    }
}

/// What a timeline's bubbles read from their surroundings: the media viewer and the chat's action facts. One per
/// model, kept as long as the model lives, so a warm chat that comes forward keeps the same objects and its bubbles
/// do not run again. The chat view hangs the viewer of the open chat's stand.
@MainActor
final class Zeitleistenstand {
    /// One viewer for every attachment of this chat; the rows only say what to open.
    let medien = MedienAuswahl()
    /// The chat's action facts for its bubbles, written only when they change (see `ChatFaktenStand`).
    let fakten = ChatFaktenStand()

    private static var staende: [ObjectIdentifier: (model: WeakModel, stand: Zeitleistenstand)] = [:]

    private struct WeakModel { weak var model: ConversationModel? }

    static func stand(fuer conversation: ConversationModel) -> Zeitleistenstand {
        let kennung = ObjectIdentifier(conversation)
        if let vorhanden = staende[kennung], vorhanden.model.model === conversation { return vorhanden.stand }
        // A model that ended or went away leaves its stand here; bounded by the warm chats plus the open one.
        staende = staende.filter { $0.value.model.model.map { !$0.istAbgebrochen } ?? false }
        let neu = Zeitleistenstand()
        staende[kennung] = (WeakModel(model: conversation), neu)
        return neu
    }
}

/// Chat timeline, newest at the bottom; scrolling to the top loads older messages.
/// Ceiling: SwiftUI LazyVStack; if long rooms stutter (AC-06), move to NSTableView with hosted cells.
private struct TimelineView: View {
    @Environment(AppModel.self) private var model
    let conversation: ConversationModel
    /// Where this timeline stands (`Zeitleistenlage`), for the room's stand and its `sendeErwartet`: read and written
    /// in handlers only. Handed over as the object, not as a binding to the flag: a binding out of an observed
    /// object compares as changed whenever the timeline is looked at again, and that ran this body three more times
    /// per chat switch (13.11.2026). The stand is nil while the timeline waits behind the open chat as a warm chat:
    /// the open room's stand is not its own.
    let lage: Zeitleistenlage
    @State private var nutzerRollt = false
    /// The one rule for the end of the chat (ChatEnde, shared with the iPhone): whether it follows its newest message,
    /// decided from the scroll position, and what the jump button counts. With it the distance to the end.
    @State private var ende = Zeitleistenende()
    /// The jump button after its delay (ChatSichtbarkeit.knopfVerzoegerung).
    @State private var knopfSichtbar = false
    /// Message that just left the composer; its bubble edges fly in once.
    @State private var ankunftID: String?
    /// The message a notification led to has been laid out; the jump may stop.
    @State private var fokusErreicht = false
    /// Briefly tinted after the jump; the tint goes away again, the message stays where it is.
    @State private var hervorgehoben: String?
    /// One announcement per open chat, not one per re-layout.
    @State private var fokusAngesagt = false
    /// Lab only: the message whose reader list the visual check opens.
    @State private var laborInfo: ChatMessage?
    /// Messages that just arrived while this chat was open; their text builds up once.
    @State private var bewegung: Set<String> = []
    /// Row ids of the last snapshot, so history paging and the first load are no arrivals.
    @State private var letzteZeilen: [String] = []
    @GlitchFensterAktiv private var fensterAktiv
    @Environment(\.accessibilityReduceMotion) private var ruhigeBewegung
    /// Width of the message column (`Zeitleistenspalte`). The album must shrink with it instead of running under a
    /// wide sidebar.
    @State private var spaltenBreite: CGFloat = 0
    @State private var rollbereichBreite: CGFloat = 0
    /// Keeps the topmost visible row in place while the reader holds the position (`Leseanker`).
    @State private var anker = Leseankerstand()
    /// The bubbles' extras come with the second picture of this timeline (`Zusatzstufe`).
    @State private var zusaetze = Zusatzstufe()
    /// How many rows the timeline shows while it opens (`Scheibenregel`).
    @State private var scheibe = Zeitleistenscheibe()

    var body: some View {
        #if DEBUG
        let _ = SyncLaborZaehler.zaehle("zeitleiste")
        #endif
        let _ = Chatwechselmessung.koerper("zeitleiste")
        // A chat that opens at its end shows its rows in slices, the newest first. A marker or a found message may
        // lie above any slice: those chats get every row at once, as before.
        let eintraege = scheibe.schnitt(conversation.albumZeilen,
                                        begrenzt: conversation.focusEventID == nil && !conversation.startetAnMarke)
        let _ = scheibe.vollstaendig && !eintraege.isEmpty
            ? Chatwechselmessung.schritt("voll", raum: conversation.roomID) : ()
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    // Above a slice there is nothing to load and no start to announce: the chat's own rows come first.
                    if !conversation.reachedStart, scheibe.vollstaendig {
                        AeltereSeiteLader(conversation: conversation, ende: ende, nutzerRollt: nutzerRollt)
                    }
                    if conversation.reachedStart, !conversation.zeilen.isEmpty, scheibe.vollstaendig,
                       let anfang = ChatLeertext.anfang(network: conversation.summary?.network,
                                                        createdHere: model.inbox.isCreatedRoom(conversation.roomID),
                                                        language: conversation.overviewLanguage) {
                        Text(anfang)
                            .font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary)
                            .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 10)
                            .accessibilityIdentifier("chat.verlauf-anfang")
                            .onAppear { laborFolgen("anfang-hinweis") }
                    }
                    ForEach(eintraege) { eintrag in
                        switch eintrag.inhalt {
                        case .einzeln(let zeile):
                            rowView(zeile)
                                .id(zeile.id)
                                .leseankerZeile(zeile.id, anker)
                                #if DEBUG
                                .background { if HoverMessung.rahmenMelden { ZeilenhoeheSonde(zeile: zeile.id) } }
                                #endif
                                .onAppear { merkeFokusErreicht(zeile.row) }
                        case .album(let gruppe, let zeile):
                            AlbumBubble(nachrichten: gruppe.nachrichten,
                                        gruppe: zeile.gruppe ?? TimelineGruppierung.info(fuer: gruppe.nachrichten[0], vorherige: nil),
                                        conversation: conversation,
                                        spaltenBreite: spaltenBreite, zeileID: zeile.id)
                                .zeilenrand(fuer: zeile.gruppe ?? TimelineGruppierung.info(fuer: gruppe.nachrichten[0], vorherige: nil),
                                            reaktionen: !(gruppe.nachrichten.last?.reactions.isEmpty ?? true))
                                .id(zeile.id)
                                .leseankerZeile(zeile.id, anker)
                                #if DEBUG
                                .background { if HoverMessung.rahmenMelden { ZeilenhoeheSonde(zeile: zeile.id) } }
                                #endif
                                .onAppear { merkeFokusErreicht(gruppe) }
                                .background {
                                    ForEach(gruppe.nachrichten.dropFirst(), id: \.id) { message in
                                        Color.clear.frame(width: 1, height: 1).id(message.id)
                                    }
                                }
                        }
                    }
                    if conversation.zeilen.isEmpty, conversation.reachedStart, !conversation.isLoadingOlder {
                        // A bridged room can exist without history (an encrypted chat the bridge cannot fetch). Say so
                        // instead of showing a silent empty surface; a chat started here asks for its first message.
                        Text(ChatLeertext.text(network: conversation.summary?.network,
                                               createdHere: model.inbox.isCreatedRoom(conversation.roomID),
                                               language: conversation.overviewLanguage))
                            .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                            .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(24)
                            .accessibilityIdentifier("chat.kein-verlauf")
                    }
                    if let tipp = conversation.tippText {
                        TippBlase(text: tipp).id("tippt")
                    }
                    ForEach(conversation.ausgang.offene(conversation.roomID)) { eintrag in
                        sendeZeile(eintrag)
                            .id("sende-\(eintrag.id.uuidString)")
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 22).padding(.vertical, 12)
                .background(alignment: .top) {
                    LesepositionHalten(stand: anker, haelt: ende.haelt).frame(width: 0, height: 0)
                        .onChange(of: ObjectIdentifier(conversation), initial: true) { nativLesen() }
                }
                // A chat shorter than the visible area stands at the bottom by the composer, like on the iPhone:
                // aligned to the top it left an empty surface below its newest message (7.11.2026). Layout, not an
                // alignment anchor: that anchor crashed Pling on fast chat switches (`verlaufUnten`).
                .verlaufUnten()
                // The anchor rule measures rows in the whole content, spacer included (`Leseankerstand.raum`).
                .coordinateSpace(.named(Leseankerstand.raum))
            }
            // A new scroll view for the first page above a start that never filled it (`Zeitleistenende.stapel`):
            // only without the slices, which let that page in a few rows at a time (`Scheibenregel`).
            .id(Wechselstaffel.aus
                ? ende.stapel(anzahl: conversation.rows.count, neueste: conversation.rows.last?.id, ruht: !nutzerRollt)
                : 0)
            // The album's column, from the scroll view's own width and never from its content: measured inside, it
            // changed with a classic scroll bar, and the bar with the album's height (`Zeitleistenspalte`, #79).
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { breite in
                rollbereichBreite = breite
                spaltenBreite = Zeitleistenspalte.breite(rollbereich: breite, rand: 22)
            }
            // A mouse plugged in or out changes the bar's room without changing the width.
            .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
                spaltenBreite = Zeitleistenspalte.breite(rollbereich: rollbereichBreite, rand: 22)
            }
            // Opens at its end; normal growth (a picture, a preview) follows through the geometry handler below.
            // A size change must not silently re-anchor the end: while a hover bar grows its row, that moved the
            // row out from under the pointer and made the bar flicker. No alignment anchor (`verlaufUnten`).
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(nil, for: .sizeChanges)
            .onScrollPhaseChange { _, phase in
                // A row sliding under a resting pointer keeps no bar; the keyboard row stays where the reader put it.
                // Only the reader's own gesture counts, not a layout-driven scroll.
                if phase == .tracking || phase == .interacting || phase == .decelerating {
                    conversation.zeilenauswahl.gescrollt()
                    // A touch alone must not abandon the initial marker. LeserGeste decides below.
                    scheibe.freigeben()
                }
            }
            .onScrollGeometryChange(for: TimelineScrollGeometrie.self) { TimelineScrollGeometrie($0) } action: { alt, neu in
                let initial = alt == neu
                if initial || alt.unten != neu.unten {
                    ende.inhaltUnten = neu.unten
                    sichtbarkeitAktualisieren(unten: neu.unten)
                }
                if initial || alt.ungefuellt != neu.ungefuellt { ende.ungefuellt = neu.ungefuellt }
                // A zero-size view also reports that it is not empty.
                if alt.gefuellt || neu.gefuellt { ende.warGefuellt = true }
                if initial || alt.lage != neu.lage {
                    let lage = neu.lage
                    // The only place that keeps the chat at its end: new rows, pictures, previews, receipts and the typing
                    // row grow the content below a following chat; a reader who moved away is never pulled back.
                    let vorher = ende.regel.folgt
                    let hielt = ende.regel.haelt
                    #if DEBUG
                    if ProcessInfo.processInfo.environment["MN_HOVER_MESSEN"] == "1" {
                        HoverMessung.versatz = lage.versatz
                        HoverMessung.inhalt = lage.inhalt
                    }
                    #endif
                    // A detached window around a found message has no live end to follow.
                    let neueste = conversation.rows.last?.id
                    // A hover bar growing its row must not pull that row from under the pointer; a new row at the end
                    // (an own message, an incoming one) still does, or a chat at its end hid what just arrived (#89).
                    let hoverHaelt = conversation.zeilenauswahl.aktiv != nil && neueste == ende.neuesteAmEnde
                    let aufbau = scheibe.regel.halteEnde(folgte: vorher, uebernommen: nutzerRollt || !ende.start.offen,
                                                         waechst: lage.inhalt > alt.lage.inhalt + ChatFolgen.ruhe,
                                                         amEnde: lage.unten <= ChatSichtbarkeit.toleranz)
                    let folgt = ende.regel.lage(lage, neueste: neueste)
                    if aufbau, !ende.regel.folgt { ende.regel.ansEnde() }
                    let ziehen = (folgt || aufbau) && !conversation.isFocused && !hoverHaelt
                        && !(conversation.startetAnMarke && conversation.markeAusstehend)
                    if lage.unten <= ChatSichtbarkeit.toleranz { ende.neuesteAmEnde = neueste }
                    laborFolgen("lage y=\(Int(lage.versatz)) inhalt=\(Int(lage.inhalt)) unten=\(Int(lage.unten)) folgt=\(ende.regel.folgt)")
                    if vorher != ende.regel.folgt { laborFolgen("folgt=\(ende.regel.folgt) unten=\(Int(lage.unten))") }
                    ende.start.bewegung(versatz: lage.versatz - alt.lage.versatz, wachstum: lage.inhalt - alt.lage.inhalt)
                    // Away from the end by scroller or keys, which report no scroll phase.
                    if !hielt, ende.regel.haelt { scheibe.freigeben() }
                    if ziehen {
                        laborFolgen("zieht ans Ende unten=\(Int(lage.unten))")
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
            }
            // The jump to the end has a view of its own: its count must not run this body again (`SprungAnsEnde`).
            .background { SprungAnsEnde(ende: ende, proxy: proxy) }
            .glitchScrollwaechter()
            // Opening at the read marker: the jump repeats per batch until the marker is laid out. The end needs no
            // such hold; the follow above keeps it.
            .modifier(ChatAmEndeHalten(aktiv: conversation.focusEventID == nil && conversation.startetAnMarke,
                                       offen: ende.start.offen,
                                       zeilen: conversation.rows.count, proxy: proxy, ziel: "read-marker", anker: .top,
                                       sprung: conversation.markenSprung, korrektur: ende.markenkorrektur,
                                       amEnde: .constant(false), nutzerRollt: $nutzerRollt,
                                       leserUebernimmt: {
                                           ende.start.abschliessen()
                                           Task { await conversation.leserUebernimmt() }
                                       },
                                       gehalten: {
                                           ende.start.gelandet()
                                           sichtbarkeitAktualisieren()
                                           if !conversation.amEndeSichtbar { ende.regel.loslassen() }
                                           conversation.markeErreicht()
                                       }))
            // A warm chat came back with new messages: it stands at its marker again, as at a fresh open.
            .onChange(of: conversation.markenSprung) {
                nutzerRollt = false
                _ = ende.start.markenSprung()
                ende.regel.loslassen()
                scheibe.freigeben()
            }
            // A warm chat came back with nothing unread: it stands at its end again, wherever the reader left it.
            // A view of its own, so that return runs no body of this timeline (`RueckkehrAnsEnde`).
            .background {
                RueckkehrAnsEnde(conversation: conversation, ende: ende, ruhe: { nutzerRollt = false },
                                 sichtPruefen: { sichtbarkeitAktualisieren() })
            }
            // A timeline built with its rows already in place gets no change of rows to decide on (issue #79): a
            // remembered window whose first delivery came before this view, a warm chat that gets a new view.
            .onAppear { entscheideStart() }
            .onChange(of: conversation.startetAnMarke) { entscheideStart() }
            .onChange(of: ReihenStand(anzahl: conversation.rows.count, neueste: conversation.rows.last?.id,
                                       gelieferteAnzahl: conversation.geliefert.count,
                                       neuesteGeliefert: conversation.geliefert.last?.id)) { alt, neu in
                if conversation.imVordergrund, conversation.startetAnMarke,
                   ende.start.markeVerschoben(vorher: alt.gelieferteAnzahl, jetzt: neu.gelieferteAnzahl,
                                               letzteVorher: alt.neuesteGeliefert, letzteJetzt: neu.neuesteGeliefert,
                                               nutzerRollt: nutzerRollt) {
                    ende.regel.loslassen()
                    ende.markenkorrektur += 1
                }
                entscheideStart()
                let angekommen = NeueNachrichtenRegel.eingetroffen(vorher: letzteZeilen, jetzt: conversation.geliefert)
                letzteZeilen = conversation.geliefert.map(\.id)
                if !angekommen.isEmpty, conversation.imVordergrund, !GlitchSystem.shared.tipptGerade {
                    bewegung.formUnion(angekommen)
                    Task {
                        try? await Task.sleep(for: .milliseconds(900))
                        bewegung.subtract(angekommen)
                    }
                }
                // An own message always brings the chat to its end, even from far above.
                if ende.regel.zeilen(neuesteVorher: alt.neueste, jetzt: conversation.rows) {
                    nutzerRollt = false
                    ende.start.abschliessen()
                    conversation.markeErreicht()
                    ende.sprung += 1
                }
                // Layout, a glitch frame or a growing row may settle a moment after the id changes: re-measure once.
                Task {
                    try? await Task.sleep(for: .milliseconds(80))
                    sichtbarkeitAktualisieren()
                }
                if let chat = lage.chat, chat.sendeErwartet, case .message(let last)? = conversation.rows.last, last.isOwn {
                    chat.sendeErwartet = false
                    ankunftID = last.id
                }
                // Only a row that really arrived: the swap into the detached window replaces every row. A warm chat
                // behind the open one is not on screen.
                if !angekommen.isEmpty, conversation.imVordergrund {
                    GlitchSystem.shared.nachrichtEingegangen(fensterLebendig: fensterAktiv)
                }
                // Only mark read what the user can actually see (bridges forward read receipts to senders).
                if NSApp.isActive { Task { await conversation.markRead() } }
                if !conversation.rows.isEmpty { Chatwechselmessung.bildMitZeilen(raum: conversation.roomID) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .messingnoZeigeImChat)) { note in
                guard let id = note.object as? String else { return }
                ende.start.abschliessen()
                ende.regel.loslassen()
                let zeigen = { proxy.zeigeImChat(id, in: conversation) { sichtbarkeitAktualisieren() } }
                if scheibe.vollstaendig { zeigen() } else {
                    scheibe.freigeben()
                    DispatchQueue.main.async { zeigen() }
                }
            }
            .onAppear {
                // Back in the inbox: this chat may have opened while another page was showing. Whether the newest
                // row is visible is decided by the measurement alone, never by the open position.
                if NSApp.isActive { Task { await conversation.markRead() } }
                if !conversation.rows.isEmpty { Chatwechselmessung.bildMitZeilen(raum: conversation.roomID) }
                // The next turn of the run loop: the first rows are drawn, their extras follow in a block of their own.
                DispatchQueue.main.async { zusaetze.bereit = true }
            }
            #if DEBUG
            // Lab only: a photographed state without UI automation. `MN_DEBUG_HOCH` scrolls away from the end,
            // `MN_DEBUG_INFO` opens the reader list of the newest own message.
            .task(id: "labor-foto-\(conversation.rows.count)") {
                let env = ProcessInfo.processInfo.environment
                guard env["MN_DEBUG_HOCH"] == "1" || env["MN_DEBUG_INFO"] == "1" || env["MN_DEBUG_ANIMATION"] == "1" else { return }
                try? await Task.sleep(for: .seconds(2))
                if env["MN_DEBUG_HOCH"] == "1", conversation.rows.count > 8,
                   let alt = conversation.rows.dropLast(min(25, conversation.rows.count - 1)).last {
                    ende.regel.loslassen()
                    proxy.scrollTo(alt.id, anchor: .top)
                }
                if env["MN_DEBUG_INFO"] == "1",
                   let eigene = conversation.rows.reversed().compactMap({ row -> ChatMessage? in
                       if case .message(let message) = row, message.isOwn, !message.readBy.isEmpty { return message }
                       return nil
                   }).first {
                    laborInfo = eigene
                }
                if env["MN_DEBUG_ANIMATION"] == "1",
                   let letzte = conversation.rows.last(where: { row in
                       if case .message(let message) = row { return !message.angezeigtEigen }
                       return false
                   }) {
                    bewegung.insert(letzte.id)
                }
            }
            .sheet(item: $laborInfo) { message in
                LeseInfoAnsicht(message: message, conversation: conversation)
            }
            #endif
            .task(id: "fokus-\(conversation.rows.count)") {
                // Jump to the message a notification or search led to. Rows arrive in batches and a lazy stack only
                // lays out what it reaches, so one `scrollTo` can land nowhere; it repeats per batch until the row
                // appears (`fokusErreicht`), like `ChatAmEndeHalten` does for the end of the chat.
                // The read receipt waits for the landing (`fokusGelandet`): before it the chat may stand at its end.
                guard conversation.focusEventID != nil, !conversation.sprungAufgegeben, !nutzerRollt else { return }
                if fokusErreicht { await conversation.fokusGelandet(); return }
                var rundenNachErreichen = 0
                for _ in 0..<40 {
                    if nutzerRollt || conversation.sprungAufgegeben || Task.isCancelled { return }
                    if let zeile = fokusZeile() { proxy.scrollTo(zeile, anchor: .center) }
                    if fokusErreicht {
                        rundenNachErreichen += 1
                        if rundenNachErreichen >= 3 { // centring settles over a few frames
                            await conversation.fokusGelandet()
                            return
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(40))
                }
            }
            .overlay(alignment: .bottom) {
                if conversation.isFocused {
                    Button {
                        model.inbox.selectRoom(id: conversation.roomID)
                    } label: {
                        Label("Zu den neuesten Nachrichten", systemImage: "arrow.down.to.line")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Capsule().fill(Theme.cyan)).shadow(radius: 6)
                    }
                    .buttonStyle(.plain).padding(.bottom, 10)
                    .accessibilityIdentifier("timeline.jumpLatest")
                } else if knopfSichtbar {
                    SprungZurNeuesten(neue: ende.neue { conversation.neueNachrichten(ab: $0) }) { springeAnsEnde() }
                        .onChange(of: ende.neue { conversation.neueNachrichten(ab: $0) }) { _, neue in
                            laborFolgen("neue=\(neue)")
                        }
                        .padding(.bottom, 10)
                        .shadow(radius: 6)
                        .transition(.opacity)
                }
            }
            .task(id: ende.knopfZeigen(nutzerRollt: nutzerRollt)) {
                // The button waits a moment and fades in: a short nudge up or a growing row must not flash it.
                let zeigen = ende.knopfZeigen(nutzerRollt: nutzerRollt)
                if zeigen {
                    try? await Task.sleep(for: ChatSichtbarkeit.knopfVerzoegerung)
                    if Task.isCancelled { return }
                }
                withAnimation(.easeOut(duration: 0.18)) { knopfSichtbar = zeigen }
                laborFolgen("knopf=\(zeigen) neue=\(ende.neue { conversation.neueNachrichten(ab: $0) })")
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await conversation.markRead() }
            }
        }
    }

    /// Row of the message the chat opens at, once it is in the loaded rows.
    private func fokusZeile() -> String? {
        guard let focus = conversation.focusEventID else { return nil }
        return conversation.rows.first { if case .message(let message) = $0 { message.eventID == focus } else { false } }?.id
    }

    private func sichtbarkeitAktualisieren(unten gemessenesUnten: CGFloat? = nil) {
        // When SwiftUI's geometry handler just delivered a fresh distance (`gemessenesUnten`), trust it: AppKit's
        // clip view can still report the pre-scroll bounds synchronously during `proxy.scrollTo("bottom")`. For
        // deferred or native-scroll checks (`gemessenesUnten == nil`), keep reading the native scroll view first
        // so a follow scroll that SwiftUI did not report still marks the open chat read (issue #26).
        let unten = gemessenesUnten ?? anker.sichtUnten() ?? ende.inhaltUnten
        let sichtbar = ChatSichtbarkeit.neuesteSichtbar(unten: unten)
        if conversation.amEndeSichtbar != sichtbar { conversation.amEndeSichtbar = sichtbar }
        #if DEBUG
        if ProcessInfo.processInfo.environment["MN_DEBUG_GEOMETRIE"] == "1" {
            print("labor.sichtbarkeit sichtbar=\(sichtbar) unten=\(unten) nativ=\(anker.sichtUnten() ?? -999) swiftui=\(ende.inhaltUnten)")
        }
        #endif
        // A visible end is read at once — also on the first measurement, which changes no Bool (idempotent per
        // newest event id). This is what catches up a fully visible chat that opened at its marker.
        if sichtbar, NSApp.isActive { Task { await conversation.markRead() } }
    }

    /// A native scroll SwiftUI may not report: measure again only when it changes whether the end is in view.
    /// The hook captures no view: a view copy would hold its own state (`anker`, a cycle) and stale environment.
    private func nativLesen() {
        anker.gerollt = { [weak anker, weak conversation] in
            guard let anker, let conversation, let unten = anker.sichtUnten() else { return }
            let sichtbar = ChatSichtbarkeit.neuesteSichtbar(unten: unten)
            guard sichtbar != conversation.amEndeSichtbar else { return }
            conversation.amEndeSichtbar = sichtbar
            if sichtbar, NSApp.isActive { Task { await conversation.markRead() } }
        }
    }

    /// The jump landed: tint the message for a moment, announce it once, then stay put.
    private func merkeFokusErreicht(_ row: TimelineRow) {
        if case .message(let message) = row { merkeFokusErreicht(AlbumGruppe([message])) }
    }

    /// An album is one row for all its pictures: the jump to any of them lands on it (review 288f7426).
    private func merkeFokusErreicht(_ gruppe: AlbumGruppe) {
        guard !fokusErreicht, let focus = conversation.focusEventID,
              FokusZeitleiste.landetAuf(gruppe, fokus: focus, aufgegeben: conversation.sprungAufgegeben) else { return }
        fokusErreicht = true
        hervorgehoben = focus
        if !fokusAngesagt {
            fokusAngesagt = true
            NSAccessibility.post(element: NSApp.mainWindow ?? NSApp, notification: .announcementRequested,
                                 userInfo: [NSAccessibility.NotificationUserInfoKey.announcement: "Mitteilung geöffnet",
                                            NSAccessibility.NotificationUserInfoKey.priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        Task {
            try? await Task.sleep(for: .seconds(2.4))
            guard hervorgehoben == focus else { return }
            if ruhigeBewegung { hervorgehoben = nil } else { withAnimation(.easeOut(duration: 0.6)) { hervorgehoben = nil } }
        }
    }

    /// Tint behind the message: a search hit keeps it while open, a notification's message only briefly after the jump.
    private func hervorhebung(_ message: ChatMessage) -> Bool {
        guard let eventID = message.eventID else { return false }
        if eventID == hervorgehoben { return true }
        return eventID == conversation.focusEventID && !conversation.fromNotification
    }

    /// Where the chat stands once its rows are there: at its end, which it then follows, or left to its marker or
    /// its found message (`ChatStartposition`). Asked when the timeline is built and at every change of its rows; the
    /// marker may find its place a page after the first rows.
    ///
    /// Asked only at a change, a timeline built with rows never decided (issue #79): it stayed with a reader who
    /// holds the position, the slices put the older rows above the first picture, and the chat stood at the top of
    /// its loaded rows until the next message.
    private func entscheideStart() {
        switch ende.start.zeilen(leer: conversation.rows.isEmpty, fokus: conversation.focusEventID != nil,
                                 startetAnMarke: conversation.startetAnMarke) {
        case .ansEnde:
            laborFolgen("start ans Ende zeilen=\(conversation.rows.count)")
            ende.regel.ansEnde()
            ende.sprung += 1
        case .loslassen:
            laborFolgen("start losgelassen zeilen=\(conversation.rows.count)")
            ende.regel.loslassen()
        case .nichts:
            break
        }
    }

    /// Back to the end and following again, the same route an own message takes.
    private func springeAnsEnde() {
        nutzerRollt = false
        ende.start.abschliessen()
        conversation.markeErreicht()
        ende.regel.ansEnde()
        ende.sprung += 1
    }

    /// An attachment that is still uploading or failed, at the end of the chat like a sent message.
    @ViewBuilder
    private func sendeZeile(_ eintrag: Sendeausgang.Eintrag) -> some View {
        let symbol: String = switch eintrag.art {
        case .bild: "photo"
        case .video: "video"
        case .sprache: "waveform"
        case .datei: "doc"
        }
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 12))
                Text(eintrag.dateiName).font(.system(size: 13)).lineLimit(1)
                if eintrag.istFehler {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.error)
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
            if let text = eintrag.meldung {
                Text(text).font(.system(size: 11)).foregroundStyle(Theme.error)
                HStack(spacing: 12) {
                    Button("Erneut senden") { Task { await conversation.erneutSenden(eintrag.id) } }
                    Button("Verwerfen") { conversation.sendeEintragVerwerfen(eintrag.id) }
                }
                .buttonStyle(.link).font(.system(size: 11, weight: .semibold))
            } else {
                Text("Wird gesendet …").font(.system(size: 11)).foregroundStyle(Theme.metaOwn)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(GlitchBlasenHintergrund(id: "sende-\(eintrag.id.uuidString)", eigen: true, ausblenden: true))
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sende.eintrag")
    }

    @ViewBuilder
    private func rowView(_ zeile: ChatZeile) -> some View {
        let row = zeile.row
        switch row {
        case .day(let date):
            HStack {
                Spacer()
                Text(date.dayLabel).font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(Capsule().fill(Theme.bgSurface)).overlay(Capsule().stroke(Theme.line))
                Spacer()
            }
            .padding(.vertical, 8)
        case .readMarker:
            // The separator stays where it belongs while a notification leads past it: it says since when the
            // messages below are new, and it does not move to the message the notification named.
            HStack(spacing: 8) {
                Rectangle().fill(Theme.cyan.opacity(0.4)).frame(height: 1)
                Text(conversation.newMessagesLabel ?? "Neue Nachrichten")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.cyan)
                    .fixedSize()
                    .accessibilityIdentifier("timeline.newMessages")
                Rectangle().fill(Theme.cyan.opacity(0.4)).frame(height: 1)
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(conversation.newMessagesLabel ?? "Neue Nachrichten")
            .onAppear {
                Chatwechselmessung.schritt("marke", raum: conversation.roomID)
            }
        case .message(let message):
            let gruppe = zeile.gruppe ?? TimelineGruppierung.info(fuer: message, vorherige: nil)
            MessageBubble(message: message, gruppe: gruppe, conversation: conversation, zusaetze: zusaetze,
                          ankunft: message.id == ankunftID, animiert: bewegung.contains(message.id))
                .padding(.horizontal, 4)
                .anrufHinweis(message, room: conversation.summary)
                .padding(.top, NachrichtenDarstellung.oben(fuer: gruppe))
                .padding(.bottom, NachrichtenDarstellung.unten(fuer: gruppe, reaktionen: !message.reactions.isEmpty))
                .background(RoundedRectangle(cornerRadius: 12).fill(hervorhebung(message) ? Theme.cyan.opacity(0.14) : .clear))
        }
    }
}

/// The scroll bookkeeping of one open timeline: the end rule and the distance to the end. The geometry handlers
/// write both at every change of the content height, many times while a chat lays out. As plain view state each
/// write re-ran the timeline's whole body and rebuilt every row (13.11.2026: 8 to 23 runs per chat switch). The body
/// reads only the facts derived here, and those change with the reader's situation, not with every point of height.
@MainActor @Observable
final class Zeitleistenende {
    /// The one rule for the end of the chat. Handlers read and write it; the body never does.
    @ObservationIgnored var regel = ChatEnde() { didSet { leiteAb() } }
    /// Part of the chat below the really visible area (`visibleRect`); the jump button only appears when it is large.
    @ObservationIgnored var inhaltUnten: CGFloat = 0 { didSet { leiteAb() } }
    /// The newest row while the chat last stood at its end. A row beyond it is new and is followed even under a
    /// hover bar (#89).
    @ObservationIgnored var neuesteAmEnde: String?
    /// The loaded rows do not fill the visible area: nothing to scroll, so older pages load without a scroll. It flips
    /// while a chat lays out; only the sentinel above the oldest row reads it (`AeltereSeiteLader`).
    var ungefuellt = false
    /// The reader holds the position (`ChatEnde.haelt`).
    private(set) var haelt = false
    /// `ChatEnde.knopfZeigen` for a resting and for a scrolling reader.
    private var knopfRuhend = false
    private var knopfRollend = false
    /// The row the jump button counts from (`ChatEnde.marke`).
    private var marke: String?
    /// Bumped by the jump button, an own message and the open at the end: one jump to the end, the follow keeps it
    /// there. Only `SprungAnsEnde` reads it. As view state of the timeline the bump at every open ran the timeline's
    /// whole body a second time, with every row in it (13.11.2026).
    var sprung = 0
    var markenkorrektur = 0
    /// Where the chat stands when it opens or comes forward again (`ChatStartposition`). Handlers write it; the body
    /// reads `offen` while it runs for new rows, which is when the hold asks.
    @ObservationIgnored var start = ChatStartposition()
    /// The rows filled the visible area at some point. The geometry handler writes it; only `stapel` reads it.
    @ObservationIgnored var warGefuellt = false
    /// The identity of the scroll view and the rows of the last picture. Not observed: the body asks while it runs.
    @ObservationIgnored private var stapelNummer = 0
    @ObservationIgnored private var gezeigt = ErsteSeite.Bild(anzahl: 0, neueste: nil)
    @ObservationIgnored private var erstesBild: ContinuousClock.Instant?

    init() { leiteAb() }

    /// The identity of the scroll view for these rows. It changes when the first page of a chat opened for the first
    /// time lands above the handful of rows a fresh timeline starts with (`ErsteSeite`). Neither a jump from
    /// `onChange` nor a scroll anchor for size changes came before the layout that built those rows from their top;
    /// a new scroll view opens at its end like a chat that opens with its rows. Asking twice for the same rows
    /// changes nothing.
    func stapel(anzahl: Int, neueste: String?, ruht: Bool) -> Int {
        let jetzt = ContinuousClock.now
        if anzahl > 0, erstesBild == nil { erstesBild = jetzt }
        let bild = ErsteSeite.Bild(anzahl: anzahl, neueste: neueste)
        if ErsteSeite.neueAnsicht(warGefuellt: warGefuellt, folgt: regel.folgt, ruht: ruht, vorher: gezeigt, jetzt: bild,
                                  seitErstemBild: erstesBild.map { jetzt - $0 }) {
            stapelNummer += 1
        }
        gezeigt = bild
        return stapelNummer
    }

    func knopfZeigen(nutzerRollt: Bool) -> Bool { nutzerRollt ? knopfRollend : knopfRuhend }

    /// What the jump button counts. The count follows the mark, so the mark is what the body depends on.
    func neue(_ zaehlen: (String?) -> Int) -> Int {
        _ = marke
        return regel.neue(zaehlen)
    }

    /// Writes a derived fact only when it changed: an equal value must not notify the body.
    private func leiteAb() {
        if haelt != regel.haelt { haelt = regel.haelt }
        let ruhend = regel.knopfZeigen(unten: inhaltUnten, nutzerRollt: false)
        if knopfRuhend != ruhend { knopfRuhend = ruhend }
        let rollend = regel.knopfZeigen(unten: inhaltUnten, nutzerRollt: true)
        if knopfRollend != rollend { knopfRollend = rollend }
        if marke != regel.marke { marke = regel.marke }
    }
}

/// The slice of one timeline (`Scheibenregel`): asked while the timeline's body runs, and the one that brings the
/// next rows a turn of the main run loop later.
@MainActor @Observable
private final class Zeitleistenscheibe {
    /// Rows of the first picture and rows a later turn adds above. A bubble costs 3 to 4 ms in the installed app, so
    /// six of them stay well inside a turn of 50 ms beside what the switch itself costs.
    static var erstes: Int { wert("messingno.messung.scheibeErste", sonst: 6) }
    static var schritt: Int { wert("messingno.messung.scheibe", sonst: 6) }

    private static func wert(_ schluessel: String, sonst: Int) -> Int {
        let gesetzt = UserDefaults.standard.integer(forKey: schluessel)
        return gesetzt > 0 ? gesetzt : sonst
    }

    /// Bumped when the next slice may come; the timeline's body reads it.
    private var stufe = 0
    /// The reader took over: no slices any more for this timeline.
    private var frei = false
    @ObservationIgnored var regel = Scheibenregel()
    @ObservationIgnored private var geplant = false

    init() { NaechsteRunde.zaehle() }

    /// Every row of the chat is shown. Valid after `schnitt` in the same body.
    var vollstaendig: Bool { regel.vollstaendig }

    func schnitt(_ alle: [AlbumZeile], begrenzt: Bool) -> ArraySlice<AlbumZeile> {
        _ = stufe
        let beginn = regel.beginn(anzahl: alle.count, kennung: { alle[$0].id },
                                  begrenzt: begrenzt && !frei && !Wechselstaffel.aus, runde: NaechsteRunde.nummer,
                                  erstes: Self.erstes, schritt: Self.schritt)
        if !regel.vollstaendig, !geplant {
            geplant = true
            NaechsteRunde.danach { [weak self] in
                guard let self else { return }
                self.geplant = false
                self.stufe += 1
            }
        }
        return alle[beginn...]
    }

    func freigeben() {
        if !frei { frei = true }
    }
}

/// What runs behind the messages of a chat: one layer behind the scroll view, nothing inside its rows.
struct ChatZeitleisteGrund: View {
    var body: some View {
        ZStack {
            ThemeChatMuster()
            GlitchSchlieren()
            GlitchRissLinien()
            GlitchLichtband()
        }
    }
}

/// What a bubble carries besides what it shows: the floating bar, the right click catcher, the anchor of its menu,
/// its sheets and its alerts. A timeline builds its first rows without them and adds them one turn of the main run
/// loop later: in the block of a chat switch they cost 13 ms for the rows on screen (14.11.2026, three rounds with
/// and without them), and nobody can reach them before the chat is drawn. Rows that appear afterwards carry them
/// from their first picture on.
@MainActor @Observable
private final class Zusatzstufe {
    var bereit = false
}

/// Shows its content once the timeline is past its first picture (`Zusatzstufe`). Its own view, so the step re-runs
/// this body and not the bubble's.
private struct AbZweitemBild<Inhalt: View>: View {
    let stufe: Zusatzstufe
    @ViewBuilder let inhalt: () -> Inhalt

    var body: some View {
        if stufe.bereit { inhalt() }
    }
}

private struct MessageBubble: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let gruppe: Nachrichtengruppe
    let conversation: ConversationModel
    let zusaetze: Zusatzstufe
    var ankunft = false
    /// Just arrived while this chat was open: the text builds up once.
    var animiert = false
    @State private var showForward = false
    @FocusState private var tastaturFokus: Bool
    @State private var translating = false
    @State private var transcript: String?
    @State private var transcribing = false
    @Environment(MedienAuswahl.self) private var medien: MedienAuswahl?
    @Environment(ChatFaktenStand.self) private var stand: ChatFaktenStand?
    @State private var zeigeReaktionen = false
    @State private var zeigeAlle = false
    @State private var zeigeInfo = false
    @State private var loeschenBestaetigen = false
    @State private var loeschGrenze: String?
    /// Laid-out widths of this bubble and its row; they decide between the bar beside the bubble and the corner
    /// button (`Leistenplatz`).
    @State private var masse = Zeilenmasse()
    /// Frame of the corner button in the row's own coordinates while it shows, else nil. It may stand above the row,
    /// and the row's hit area takes in exactly this rectangle, so its upper half takes clicks and hover too (#29).
    @State private var knopfRahmen: CGRect?

    /// The service and bridge limits of this room; the bar and the picker read only this.
    private var reaktionsregel: Reaktionsregel {
        Reaktionsregel.regel(network: conversation.summary?.network ?? .matrix,
                             bridge: ChatFaktenStand.fakten(stand, inbox: model.inbox, roomID: conversation.roomID)?.bridge)
    }

    /// Ending a poll needs `m.poll.end` at the service; the card shows the button only then.
    private var umfrageBeendenErlaubt: Bool {
        let netzwerk = conversation.summary?.network ?? .matrix
        let features = ChatFaktenStand.fakten(stand, inbox: model.inbox, roomID: conversation.roomID)?.bridge?.features
        return features?.pollEnd ?? TeilenKatalog.kannUmfrageBeenden(netzwerk)
    }

    private func reagiere(_ emoji: String) {
        zeigeReaktionen = false
        #if DEBUG
        // Lab only: proves that a click on the bar of an image, video or file row really reaches the reaction.
        if ProcessInfo.processInfo.environment["MN_DEBUG_HOVER"] == "1" {
            print("reaktion.labor zeile=\(message.id) emoji=\(emoji)")
        }
        #endif
        let eigene = message.reactions.filter(\.mine).map(\.key)
        Task { await conversation.toggleReaction(Reaktionen.schluessel(fuer: emoji, eigene: eigene), on: message) }
    }

    private func oeffneAlle() {
        zeigeReaktionen = false
        DispatchQueue.main.async { zeigeAlle = true }
    }

    /// Wording of the delete confirmation. It names what happens locally and that the service decides the rest;
    /// a bridge refusal arrives as a notice in the chat, never as a fake success.
    private var loeschBestaetigung: String {
        Loeschtexte.bestaetigung(netz: conversation.summary?.network ?? .matrix, eigen: message.isOwn)
    }

    /// Every action closes the menu first, so the next view is not hidden behind a stale popover.
    private var menueAktionen: [ReaktionsAktion] {
        var aktionen: [ReaktionsAktion] = [
            ReaktionsAktion(titel: "Antworten", symbol: "arrowshape.turn.up.left") {
                zeigeReaktionen = false
                conversation.replyingTo = message
            },
        ]
        // Only where the bridge forwards edits and inside its window; otherwise the item is not there at all.
        if conversation.kannBearbeiten(message) {
            aktionen.append(ReaktionsAktion(titel: "Bearbeiten", symbol: "pencil") {
                zeigeReaktionen = false
                conversation.beginneBearbeiten(message)
            })
        }
        // Text and attachments alike (`Weiterleitung.art`): a voice message goes out as itself, not as its file name.
        if Weiterleitung.art(fuer: message) != nil {
            aktionen.append(ReaktionsAktion(titel: "Weiterleiten", symbol: "arrowshape.turn.up.right") {
                zeigeReaktionen = false
                showForward = true
            })
        }
        if !message.body.isEmpty {
            aktionen.append(ReaktionsAktion(titel: "Übersetzen", symbol: "character.bubble") {
                zeigeReaktionen = false
                translating = true
            })
            aktionen.append(ReaktionsAktion(titel: "Kopieren", symbol: "doc.on.doc") {
                zeigeReaktionen = false
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(message.body, forType: .string)
            })
        }
        let gemerkt = model.inbox.isBookmarked(message.eventID)
        aktionen.append(ReaktionsAktion(titel: gemerkt ? "Lesezeichen entfernen" : "Merken",
                                        symbol: gemerkt ? "bookmark.slash" : "bookmark") {
            zeigeReaktionen = false
            model.inbox.toggleBookmark(message, roomID: conversation.roomID,
                                       roomName: conversation.summary?.name ?? "")
        })
        // Who read it is a question about one's own message; the sheet shows readers and the rest of the group.
        if message.isOwn {
            aktionen.append(ReaktionsAktion(titel: "Info", symbol: "info.circle") {
                zeigeReaktionen = false
                DispatchQueue.main.async { zeigeInfo = true }
            })
        }
        if conversation.kannLoeschen(message) {
            aktionen.append(ReaktionsAktion(titel: message.isOwn ? "Für alle löschen" : "Nachricht löschen",
                                            symbol: "trash") {
                zeigeReaktionen = false
                if case .abgelaufen(let text) = conversation.redaktionsZustand(fuer: message) {
                    loeschGrenze = text
                } else {
                    loeschenBestaetigen = true
                }
            })
        }
        return aktionen
    }

    var body: some View {
        #if DEBUG
        let _ = HoverMessung.zaehleBubble()
        let _ = SyncLaborZaehler.zaehle("blase")
        #endif
        let _ = Chatwechselmessung.koerper("blase")
        VStack(alignment: message.angezeigtEigen ? .trailing : .leading, spacing: NachrichtenDarstellung.nameAbstand) {
            if gruppe.zeigtAbsender {
                Text(message.senderName).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.dynamisch(ChatAkzent.farbe(fuer: message.senderID)))
                    .glitchTextGrund(markiert: message.eventID != nil && message.eventID == conversation.focusEventID)
                    .padding(.leading, 2)
            }
            VStack(alignment: .leading, spacing: 5) {
                if let absender = message.weitergeleitetVon {
                    WeiterleitungKopfzeile(absender: absender, eigen: message.angezeigtEigen)
                }
                if let reply = message.replyPreview {
                    Text(reply).font(.system(size: 12.5)).foregroundStyle(message.angezeigtEigen ? Theme.metaOwn : Theme.textSecondary).lineLimit(2)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .overlay(alignment: .leading) { Rectangle().fill(Theme.cyan).frame(width: 3) }
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.gray.opacity(0.08)))
                }
                if istVideoBlase {
                    // The bubble hugs the video: surface in the event's aspect ratio, metadata as an overlay inside
                    // its lower right corner. The capsule is never cut; its text shrinks before that happens.
                    VStack(alignment: .leading, spacing: 6) {
                        Button { medien?.oeffnen(message, in: conversation) } label: {
                            VideoVorschau(message: message, conversation: conversation,
                                          breite: videoMasse.width, hoehe: videoMasse.height) {
                                VideoMetazeile(message: message)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("message.video")
                        captionView(breite: videoMasse.width)
                        sendeFehlerZeile
                    }
                    .frame(width: videoMasse.width, alignment: .leading)
                } else {
                    HStack(alignment: .lastTextBaseline, spacing: 8) {
                        content
                        metaZeile
                        sendeFehlerZeile
                    }
                }
                BotKnopfLeiste(message: message, conversation: conversation)
            }
            .padding(.horizontal, isMedia || nurEmoji || istVideoBlase ? 4 : 12)
            .padding(.vertical, isMedia || nurEmoji || istVideoBlase ? 4 : 8)
            .background(GlitchBlasenHintergrund(id: message.id, eigen: message.angezeigtEigen, ankunft: ankunft,
                                                ausblenden: isMedia || nurEmoji,
                                                raumID: conversation.roomID, absenderID: message.senderID,
                                                spitze: gruppe.endet, nurRahmen: isMedia, ohneBlase: nurEmoji))
            // Bar, badge, hover, right click and menu anchor hang on the bubble's own bounds, not on the 560 pt
            // width cap below: on the cap the bar sat at its far edge, far from a short bubble.
            // The hover controls are an overlay and never take space or change the row's height. They never lie on
            // text, so selecting text keeps working under the pointer (#29): the bar beside the bubble at its top
            // in the free part of the row, and in a row too narrow for that the corner button (Leistenort).
            .overlay(alignment: message.angezeigtEigen ? .topLeading : .topTrailing) {
                AbZweitemBild(stufe: zusaetze) {
                    Leistenplatz(masse: masse, eigen: message.angezeigtEigen) { schwebendeLeiste } knopf: { reaktionsKnopf }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { masse.blasenBreite = $0 }
            #if DEBUG
            // Lab only (`MN_DEBUG_HOVER=1`): the bubble's frame, so a pointer run can aim at its text at any width.
            .background {
                if HoverMessung.rahmenMelden {
                    Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { r in
                        print("hover.blase \(message.id) \(Int(r.minX)) \(Int(r.minY)) \(Int(r.width)) \(Int(r.height))")
                    }
                }
            }
            #endif
            // Existing reactions stick to the bubble like a messenger badge: a few points over the lower edge,
            // own bottom-right, incoming bottom-left.
            .reaktionsAbzeichen(message, eigen: message.angezeigtEigen, in: conversation)
            // Hover lives on the row (`HoverRegelModifier` below), so the bar that floats over the bubble never takes
            // the pointer away from its own row.
            .overlay { AbZweitemBild(stufe: zusaetze) { RechtsklickFang { zeigeReaktionen = true } } }
            .overlay(alignment: .bottom) {
                // The menu hangs below the bubble, not over the attachment. A one-point anchor is enough; it takes
                // no clicks itself.
                AbZweitemBild(stufe: zusaetze) {
                    Color.clear
                        .frame(width: 1, height: 1)
                        .offset(y: 10)
                        .allowsHitTesting(false)
                        .popover(isPresented: $zeigeReaktionen, arrowEdge: .top) {
                            ReaktionsMenue(message: message, regel: reaktionsregel,
                                           onWaehlen: reagiere, onAlle: oeffneAlle,
                                           aktionen: menueAktionen, namen: conversation.reaktionsNamen)
                        }
                }
            }
            // The cap only limits the proposal (text wraps at 560 pt); it comes after the bubble's overlays.
            .frame(maxWidth: 560, alignment: message.angezeigtEigen ? .trailing : .leading)
            // Sheets, alerts and the translation hang on a clear layer of the same frame, so the translation still
            // points at the bubble.
            .background { AbZweitemBild(stufe: zusaetze) { blaetter } }
        }
        .frame(maxWidth: .infinity, alignment: message.angezeigtEigen ? .trailing : .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { masse.zeilenBreite = $0 }
        .coordinateSpace(.named(ZeilenTreffer.raum))
        // The hit area is the row itself, so it never takes clicks or drags meant for the text of the row above
        // (#29). Only while the corner button shows does it take in that button's rectangle above the row: a hit
        // shape limits its overlays too, and without it the button's upper half took neither click nor hover.
        .contentShape(ZeilenTreffer(knopf: knopfRahmen))
        // The one hover rule of the row (350 ms first bar, neighbour immediately, short grace). It wraps the bubble,
        // its badge and the floating bar, so the bar showing up under the pointer never counts as leaving the row.
        .modifier(HoverRegelModifier(zeile: message.id, conversation: conversation))
        // Keyboard: focusing a message brings its reaction row out; VoiceOver offers the same actions directly. A
        // click also focuses the row, and that bar already comes from hover, so only a keyboard change counts.
        .focusable()
        // No system focus ring: on macOS it drew a red rectangle around bubble and floating bar (Nachtrag 1).
        // The visible focus indicator is the row's reaction bar, which appears on keyboard focus and is rounded.
        .focusEffectDisabled()
        .focused($tastaturFokus)
        #if DEBUG
        // Lab only: gives this row the keyboard focus without a pointer, e.g. `MN_DEBUG_FOKUS=h3`. Full keyboard
        // access is off on this Mac, so Tab does not reach the rows; the focus system is the same one.
        .task(id: "lab-fokus-\(message.id)") {
            guard ProcessInfo.processInfo.environment["MN_DEBUG_FOKUS"] == message.id else { return }
            try? await Task.sleep(for: .seconds(2))
            tastaturFokus = true
        }
        // Lab only: opens this row's message menu the way a right click does, e.g. `MN_DEBUG_MENUE=e2`.
        .task(id: "lab-menue-\(message.id)") {
            guard ProcessInfo.processInfo.environment["MN_DEBUG_MENUE"] == message.id else { return }
            try? await Task.sleep(for: .seconds(2))
            zeigeReaktionen = true
        }
        #endif
        .onChange(of: tastaturFokus) { _, neu in
            if neu {
                // A click sets the focus on mouse-down, often before the pointer's enter arrives. One short beat
                // later the rule can tell it from a keyboard traversal; a keyboard focus is just as immediate.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    guard tastaturFokus else { return }
                    withAnimation(.easeOut(duration: 0.12)) { conversation.zeilenauswahl.fokusSetzen(message.id) }
                }
            } else {
                conversation.zeilenauswahl.fokusVerlieren(message.id)
            }
        }
        .accessibilityAction(named: "Reagieren") { zeigeReaktionen = true }
        .accessibilityAction(named: "Antworten") { conversation.replyingTo = message }
    }

    /// The sheets, the alerts and the translation of this bubble, on a layer that shows nothing and takes no click.
    private var blaetter: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .sheet(isPresented: $showForward) {
                ForwardPicker(message: message, conversation: conversation)
            }
            .sheet(isPresented: $zeigeInfo) {
                LeseInfoAnsicht(message: message, conversation: conversation)
            }
            .modifier(TranslatePresentation(isPresented: $translating, text: message.body))
            .sheet(isPresented: $zeigeAlle) {
                ReaktionsAuswahl(regel: reaktionsregel,
                                 onWaehle: { emoji in reagiere(emoji); zeigeAlle = false },
                                 onSchliessen: { zeigeAlle = false })
            }
            .alert(message.isOwn ? "Für alle löschen?" : "Nachricht löschen?", isPresented: $loeschenBestaetigen) {
                Button("Abbrechen", role: .cancel) {}
                Button("Löschen", role: .destructive) {
                    Task { await conversation.loesche(message) }
                }
            } message: {
                Text(loeschBestaetigung)
            }
            .alert("Dienst löscht nicht mehr", isPresented: Binding(
                get: { loeschGrenze != nil },
                set: { if !$0 { loeschGrenze = nil } })
            ) {
                Button("OK") { loeschGrenze = nil }
            } message: {
                Text(loeschGrenze ?? "")
            }
    }

    /// The floating bar of this bubble; it hangs beside the bubble at its top (Leistenort).
    private var schwebendeLeiste: some View {
        SchwebendeLeiste(zeile: message.id, conversation: conversation) { quickActions }
    }

    /// Stands in for the bar where the row has no room beside the bubble: one small button at the bubble's free
    /// top corner that opens the reaction menu of the right click.
    private var reaktionsKnopf: some View {
        SchwebendeLeiste(zeile: message.id, conversation: conversation, breite: Leistenort.knopfMass) {
            Button { zeigeReaktionen = true } label: {
                Image(systemName: "face.smiling").font(.system(size: 11, weight: .semibold))
                    .frame(width: Leistenort.knopfMass, height: Leistenort.knopfMass)
                    .background(Circle().fill(Theme.bgElevated))
                    .overlay(Circle().stroke(Theme.line))
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(ZeilenTreffer.raum)) } action: { knopfRahmen = $0 }
            .onDisappear { knopfRahmen = nil }
            .buttonStyle(QuickActionStyle())
            .help("Reagieren")
            .accessibilityLabel("Reagieren")
            .accessibilityIdentifier("message.reagieren")
        }
    }

    private var isMedia: Bool {
        switch message.kind { case .image, .sticker: true; default: false }
    }

    /// A line of one to three emoji stands alone: large, without a bubble.
    private var nurEmoji: Bool {
        switch message.kind {
        case .text, .emote: Nachrichtenart.nurEmoji(message.body)
        default: false
        }
    }

    /// A line that is only a web address gets the link mark and the accent colour.
    private var nurLink: Bool {
        switch message.kind {
        case .text: Nachrichtenart.nurLink(message.body)
        default: false
        }
    }

    /// Hover toolbar like in Slack/Discord: the same reaction bar as the right-click menu and reply.
    private var quickActions: some View {
        HStack(spacing: 2) {
            Reaktionsleiste(message: message, regel: reaktionsregel, kompakt: true,
                            onWaehlen: reagiere, onAlle: oeffneAlle)
            Button { conversation.replyingTo = message } label: {
                Image(systemName: "arrowshape.turn.up.left").font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 24)
                    .background(Capsule().fill(Theme.bgElevated))
                    .overlay(Capsule().stroke(Theme.line))
            }
            .buttonStyle(QuickActionStyle())
            .help("Antworten")
            .accessibilityLabel("Antworten")
        }
    }

    @ViewBuilder private var content: some View {
        switch message.kind {
        case .text, .notice, .emote:
            if nurEmoji {
                Text(message.body)
                    .font(.system(size: 34))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
            } else if nurLink {
                Label {
                    EntschluesselungsText(text: message.body, aktiv: animiert)
                        .foregroundStyle(Theme.cyan)
                } icon: {
                    Image(systemName: "link").font(.system(size: 11, weight: .semibold))
                }
                .font(.system(size: 14))
                .textSelection(.enabled)
            } else {
                EntschluesselungsText(text: message.body.isEmpty ? "Nachricht" : message.blasenText, aktiv: animiert)
                    .font(.system(size: 14)).foregroundStyle(Theme.textPrimary).textSelection(.enabled)
            }
        case .undecryptable:
            SchluesselHinweisAnsicht(notice: message.keyNotice() ?? SchluesselAnzeige.notice(nil, receivedAt: nil),
                                     eigen: message.angezeigtEigen,
                                     status: conversation.schluesselRettung?.text) {
                Task { await conversation.retryDecryption() }
            }
        case .image, .sticker:
            VStack(alignment: .leading, spacing: 6) {
                Thumbnail(message: message, conversation: conversation)
                captionView(breite: medienBreite(maxSize: 280, fallback: 200))
            }
            .frame(width: medienBreite(maxSize: 280, fallback: 200), alignment: .leading)
        case .audio(let name):
            VStack(alignment: .leading, spacing: 6) {
                SprechnachrichtAnsicht(id: message.id, dauer: message.voiceNote?.duration,
                                       wellenform: message.voiceNote?.waveform, name: name, eigen: message.angezeigtEigen,
                                       folge: { id in
                                           Sprachfolge.eintrag(nach: id, in: conversation.rows) { nachricht, dateiname in
                                               await conversation.mediaFile(for: nachricht, fileName: dateiname)
                                           }
                                       }) {
                    await conversation.mediaFile(for: message, fileName: name.isEmpty ? "audio.m4a" : name)
                }
                if let transcript {
                    Text(transcript).font(.system(size: 13).italic()).foregroundStyle(Theme.textPrimary).textSelection(.enabled)
                } else {
                    Button(transcribing ? "Wird transkribiert …" : "In Text umwandeln") { transcribe(name) }
                        .buttonStyle(.link).font(.system(size: 12)).disabled(transcribing)
                        .accessibilityIdentifier("message.transcribe")
                        .onAppear {
                            #if DEBUG
                            if ProcessInfo.processInfo.environment["MN_DEBUG_TRANSCRIBE"] == "1", !transcribing {
                                transcribe(name)
                            }
                            #endif
                        }
                }
            }
            // A stored transcript is shown at once, also after a restart; the store is the one rule (Abschrift).
            .task(id: Abschrift.schluessel(message)) {
                guard transcript == nil else { return }
                transcript = await conversation.abschriftAblage.text(fuer: Abschrift.schluessel(message))
            }
            #if DEBUG
            // Lab only: writes an invented transcript through the real store, so a second start shows it again.
            .task(id: "lab-abschrift-\(message.id)") {
                let env = ProcessInfo.processInfo.environment
                guard env["MN_DEBUG_ABSCHRIFT_ZEILE"] == message.id,
                      let text = env["MN_DEBUG_ABSCHRIFT"] else { return }
                await conversation.abschriftAblage.speichere(text, eventID: Abschrift.schluessel(message),
                                                             roomID: conversation.roomID)
                transcript = text
            }
            #endif
        case .redacted:
            Label("Nachricht gelöscht", systemImage: "trash").font(.system(size: 13).italic()).foregroundStyle(message.angezeigtEigen ? Theme.metaOwn : Theme.textSecondary)
        case .video:
            VStack(alignment: .leading, spacing: 6) {
                if message.istGifVideo {
                    ChatGifVideo(message: message, conversation: conversation, maxSize: 320,
                                 accessibilityLabel: "GIF öffnen") {
                        medien?.oeffnen(message, in: conversation)
                    }
                } else {
                    Button { medien?.oeffnen(message, in: conversation) } label: {
                        ZStack {
                            StoryThumbnail(messageID: message.id, conversation: conversation, height: 200)
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 40))
                                .foregroundStyle(.white, Theme.cyan)
                                .shadow(radius: 5)
                        }
                        .frame(maxWidth: 320)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("message.video")
                }
                captionView(breite: message.istGifVideo
                            ? medienBreite(maxSize: 320, fallback: 240)
                            : medienBreite(maxSize: 320, fallback: 320))
            }
            .frame(width: message.istGifVideo
                   ? medienBreite(maxSize: 320, fallback: 240)
                   : medienBreite(maxSize: 320, fallback: 320), alignment: .leading)
        case .file(let name):
            if message.istKontaktkarte {
                KontaktAusAnhangAnsicht(message: message, conversation: conversation,
                                       name: message.kontaktName ?? "Kontakt")
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Button { medien?.oeffnen(message, in: conversation) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: AnhangAnzeige.symbol(mime: message.mediaMime, name: name))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.cyan)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(name.isEmpty ? "Anhang öffnen" : MedienName.sicher(name))
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(2)
                                HStack(spacing: 4) {
                                    if let typ = AnhangAnzeige.typName(mime: message.mediaMime, name: name) {
                                        Text(typ)
                                    }
                                    if let groesse = AnhangAnzeige.groesse(message.mediaSize) {
                                        Text("· \(groesse)")
                                    }
                                }
                                .font(.system(size: 10.5))
                                .foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("message.file")
                    captionView()
                }
            }
        case .location:
            if let uri = message.geoURI {
                StandortKarteAnsicht(geoURI: uri, beschreibung: message.standortBeschreibung)
            } else {
                Label(message.body.isEmpty ? "Standort" : message.body, systemImage: "mappin.and.ellipse")
                    .font(.system(size: 13)).foregroundStyle(Theme.cyan)
            }
        case .other(let art):
            if message.umfrage != nil {
                UmfrageKarteAnsicht(message: message, conversation: conversation,
                                    beendenErlaubt: umfrageBeendenErlaubt)
            } else {
                // An unknown media type keeps a placeholder with the sender's file name instead of an empty bubble.
                Label(message.body.isEmpty ? "Anhang (\(art))" : message.body, systemImage: "paperclip")
                    .font(.system(size: 13)).foregroundStyle(message.angezeigtEigen ? Theme.metaOwn : Theme.textSecondary)
            }
        }
    }

    /// MSC2530 caption in the same bubble as its media. Rendered like normal message text: links are detected, the
    /// text is selectable/copyable and always shown whole. The file name never reaches this view —
    /// `caption` is nil unless the event really carried a caption.
    @ViewBuilder private func captionView(breite: CGFloat? = nil) -> some View {
        if let caption = message.caption, !caption.isEmpty {
            CaptionText(text: caption, maxWidth: breite)
                .padding(.horizontal, 2)
                .padding(.bottom, 2)
        } else if let link = message.originalLink {
            OriginalLinkZeile(link: link, maxWidth: breite)
                .padding(.horizontal, 2)
                .padding(.bottom, 2)
        }
    }

    /// The media width the caption wraps in. It matches `ChatBildAnsicht`/`ChatGifVideo`, so the bubble closes on the
    /// picture instead of leaving a wide empty area.
    private func medienBreite(maxSize: CGFloat, fallback: CGFloat) -> CGFloat {
        guard let groesse = message.bildGroesse, groesse.width > 0, groesse.height > 0 else { return fallback }
        let skala = min(1, maxSize / max(groesse.width, groesse.height))
        return (groesse.width * skala).rounded()
    }

    /// Only a real film bubble takes the hugging layout. A GIF stays an animated picture in its old frame.
    private var istVideoBlase: Bool {
        if case .video = message.kind { return !message.istGifVideo }
        return false
    }

    /// The fixed video surface from the event's own video info. Loading, error and picture share it, so no row jumps.
    private var videoMasse: CGSize {
        VideoVorschauRegel.masse(fuer: message.bildGroesse)
    }

    /// „bearbeitet“, time and the check marks. Inside a bubble they keep their old colours; over a video the same
    /// content is drawn white on a dark capsule by `VideoMetazeile`.
    private var metaZeile: some View {
        HStack(spacing: 3) {
            metaInhalt
        }
        .font(.system(size: 10.5))
        .foregroundStyle(message.angezeigtEigen ? Theme.metaOwn : Theme.textSecondary)
    }

    @ViewBuilder private var metaInhalt: some View {
        if message.isEdited { Text("bearbeitet") }
        Text(message.anzeigezeit.formatted(date: .omitted, time: .shortened))
        if message.angezeigtEigen { SendeHaken(message: message) }
    }

    /// The send failure and bridge-redelivery rows stay below the surface; they need buttons and must not cover it.
    @ViewBuilder private var sendeFehlerZeile: some View {
        if message.isOwn, message.sendState == .failed {
            HStack(spacing: 12) {
                // The row names the cause: a late refusal from the send queue ("zu groß", a timeout, a
                // lost connection) must not look like any other failure.
                Text(message.sendFehler.map { Sendefehler.kurz(Sendefehler.art(fuerText: $0)) } ?? "Nicht gesendet")
                Button("Erneut senden") { Task { await conversation.erneutSenden(message) } }
                Button("Verwerfen") { Task { await conversation.sendeverwerfen(message) } }
            }
            .buttonStyle(.link).font(.system(size: 10.5, weight: .semibold))
            .accessibilityIdentifier("message.retry")
        } else if message.isOwn, message.mediaURL != nil, conversation.bridgeLehntAb(message) {
            // The upload itself worked; the bridge could not fetch the media. A new event with the same
            // mxc URI delivers it without uploading the file again.
            HStack(spacing: 12) {
                Text("Nicht zugestellt")
                Button("Erneut zustellen") { Task { await conversation.erneutZustellen(message) } }
                    .disabled(message.eventID.map { conversation.zustellungLaeuft.contains($0) } ?? true)
            }
            .buttonStyle(.link).font(.system(size: 10.5, weight: .semibold))
            .accessibilityIdentifier("message.redeliver")
        }
    }

    private func transcribe(_ name: String) {
        transcribing = true
        Task {
            defer { transcribing = false }
            // Read before the download and the recognition: those take seconds, and a sign-out in that window must
            // reject the late write instead of recreating file and key (B2).
            let lauf = await Abschrift.lauf(in: conversation.abschriftAblage)
            guard let file = await conversation.mediaFile(for: message, fileName: name.isEmpty ? "audio.m4a" : name) else {
                transcript = Abschriftergebnis.fehler(Abschrift.ladefehler).anzeige
                return
            }
            defer { try? FileManager.default.removeItem(at: file) }
            let ergebnis: Abschriftergebnis
            do { ergebnis = .text(try await OnDeviceAI.transcribe(fileURL: file)) }
            catch { ergebnis = .fehler(error.localizedDescription) }
            transcript = ergebnis.anzeige
            // Only a real text is stored; an error stays on the row and never enters the cache.
            if let text = Abschrift.speicherbar(ergebnis) {
                await Abschrift.speichere(text, fuer: message, roomID: conversation.roomID, lauf: lauf,
                                          in: conversation.abschriftAblage)
            }
        }
    }
}

/// Several pictures/videos in one WhatsApp-like bubble. Each tile opens the shared viewer; a tile's context menu
/// reacts to or deletes that single picture. The reaction bar of the bubble itself belongs to the newest picture and
/// sits outside the grid, never over a tile.
private struct AlbumBubble: View {
    @Environment(AppModel.self) private var model
    @Environment(MedienAuswahl.self) private var medien: MedienAuswahl?
    @Environment(ChatFaktenStand.self) private var stand: ChatFaktenStand?
    let nachrichten: [ChatMessage]
    let gruppe: Nachrichtengruppe
    let conversation: ConversationModel
    /// Width of the message column; the album never grows past it.
    var spaltenBreite: CGFloat = 0
    /// Timeline row of the album (its first picture): hover and keyboard focus name the same row as every other row.
    let zeileID: String

    @State private var zeigeReaktionen = false
    @State private var loeschKandidat: ChatMessage?
    @State private var loeschGrenze: String?
    @State private var zeigeAlle = false
    @FocusState private var tastaturFokus: Bool

    private var erste: ChatMessage { nachrichten[0] }
    private var letzte: ChatMessage { nachrichten[nachrichten.count - 1] }

    /// The grid and its caption share one width, so the bubble hugs them instead of the chat column. The column is
    /// measured by the timeline; before the first measurement the 540 pt maximum is a safe fallback.
    private var albumBreite: CGFloat {
        AlbumRasterLayout.breite(container: spaltenBreite > 0 ? spaltenBreite : AlbumRasterLayout.macBreite,
                                 plattform: .mac)
    }

    private var reaktionsregel: Reaktionsregel {
        Reaktionsregel.regel(network: conversation.summary?.network ?? .matrix,
                             bridge: ChatFaktenStand.fakten(stand, inbox: model.inbox, roomID: conversation.roomID)?.bridge)
    }

    private var albumAktionen: [ReaktionsAktion] {
        var aktionen: [ReaktionsAktion] = [
            ReaktionsAktion(titel: "Antworten", symbol: "arrowshape.turn.up.left") {
                zeigeReaktionen = false
                conversation.replyingTo = letzte
            },
        ]
        if conversation.kannLoeschen(letzte) {
            aktionen.append(ReaktionsAktion(titel: letzte.isOwn ? "Für alle löschen" : "Nachricht löschen",
                                            symbol: "trash") {
                zeigeReaktionen = false
                if case .abgelaufen(let text) = conversation.redaktionsZustand(fuer: letzte) {
                    loeschGrenze = text
                } else {
                    loeschKandidat = letzte
                }
            })
        }
        return aktionen
    }

    var body: some View {
        VStack(alignment: erste.angezeigtEigen ? .trailing : .leading, spacing: NachrichtenDarstellung.nameAbstand) {
            if gruppe.zeigtAbsender {
                Text(erste.senderName).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.cyan)
                    .padding(.leading, 2)
            }
            VStack(alignment: .leading, spacing: 4) {
                AlbumRaster(nachrichten: nachrichten, conversation: conversation, maxWidth: albumBreite,
                            onOpen: { medien?.oeffnen($0, in: conversation) },
                            onReaktion: { message, emoji in
                                Task { await conversation.toggleReaction(emoji, on: message) }
                            },
                            onLoeschen: { message in
                                if case .abgelaufen(let text) = conversation.redaktionsZustand(fuer: message) {
                                    loeschGrenze = text
                                } else {
                                    loeschKandidat = message
                                }
                            })
                if let unterschrift = letzte.caption, !unterschrift.isEmpty {
                    CaptionText(text: unterschrift, maxWidth: albumBreite - 18)
                        .padding(.horizontal, 9)
                }
            }
            .padding(AlbumRasterLayout.rand)
            .frame(width: albumBreite + AlbumRasterLayout.kontur, alignment: .leading)
            .background(GlitchBlasenHintergrund(id: "album-\(erste.id)", eigen: erste.angezeigtEigen, ausblenden: true,
                                                raumID: conversation.roomID, absenderID: erste.senderID,
                                                spitze: gruppe.endet))
            // The bar floats inside the album's top corner, outside the grid's layout (top right when it fits).
            .overlay(alignment: erste.angezeigtEigen || albumBreite >= SchwebendeLeisteMass.breite ? .topTrailing : .topLeading) {
                schwebendeLeiste.padding(.top, SchwebendeLeisteMass.rand)
            }
            .reaktionsAbzeichen(letzte, eigen: erste.angezeigtEigen, in: conversation)
            .overlay(RechtsklickFang { zeigeReaktionen = true })
            .overlay(alignment: .bottom) {
                // The bubble menu hangs below the album, not over a picture.
                Color.clear.frame(width: 1, height: 1).offset(y: 10).allowsHitTesting(false)
                    .popover(isPresented: $zeigeReaktionen, arrowEdge: .top) {
                        ReaktionsMenue(message: letzte, regel: reaktionsregel,
                                       onWaehlen: { emoji in
                                           zeigeReaktionen = false
                                           Task { await conversation.toggleReaction(emoji, on: letzte) }
                                       },
                                       onAlle: { zeigeReaktionen = false },
                                       aktionen: albumAktionen, namen: conversation.reaktionsNamen)
                    }
            }
            .alert(loeschKandidat?.isOwn == true ? "Für alle löschen?" : "Nachricht löschen?",
                   isPresented: Binding(get: { loeschKandidat != nil },
                                        set: { if !$0 { loeschKandidat = nil } })) {
                Button("Abbrechen", role: .cancel) { loeschKandidat = nil }
                Button("Löschen", role: .destructive) {
                    if let message = loeschKandidat { Task { await conversation.loesche(message) } }
                    loeschKandidat = nil
                }
            } message: {
                Text(loeschKandidat.map { Loeschtexte.bestaetigung(netz: conversation.summary?.network ?? .matrix,
                                                                   eigen: $0.isOwn) } ?? "")
            }
            .alert("Dienst löscht nicht mehr", isPresented: Binding(
                get: { loeschGrenze != nil },
                set: { if !$0 { loeschGrenze = nil } })
            ) {
                Button("OK") { loeschGrenze = nil }
            } message: {
                Text(loeschGrenze ?? "")
            }
        }
        .frame(maxWidth: .infinity, alignment: erste.angezeigtEigen ? .trailing : .leading)
        .contentShape(Rectangle())
        // The album's tiles are buttons of their own; the hover belongs to the whole row. The same rule as every
        // other row: 350 ms for the first bar, a neighbour immediately (HoverRegelModifier).
        .modifier(HoverRegelModifier(zeile: zeileID, conversation: conversation))
        .focusable()
        // No system focus ring: on macOS it drew a red rectangle around bubble and floating bar (Nachtrag 1).
        // The visible focus indicator is the row's reaction bar, which appears on keyboard focus and is rounded.
        .focusEffectDisabled()
        .focused($tastaturFokus)
        .onChange(of: tastaturFokus) { _, neu in
            if neu {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    guard tastaturFokus else { return }
                    withAnimation(.easeOut(duration: 0.12)) { conversation.zeilenauswahl.fokusSetzen(zeileID) }
                }
            } else {
                conversation.zeilenauswahl.fokusVerlieren(zeileID)
            }
        }
        .sheet(isPresented: $zeigeAlle) {
            ReaktionsAuswahl(regel: reaktionsregel,
                             onWaehle: { emoji in reagiere(emoji); zeigeAlle = false },
                             onSchliessen: { zeigeAlle = false })
        }
        .accessibilityAction(named: "Reagieren") { zeigeReaktionen = true }
    }

    private var schwebendeLeiste: some View {
        SchwebendeLeiste(zeile: zeileID, conversation: conversation) { quickActions }
    }

    private func reagiere(_ emoji: String) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MN_DEBUG_HOVER"] == "1" {
            print("reaktion.labor zeile=\(letzte.id) emoji=\(emoji)")
        }
        #endif
        let eigene = letzte.reactions.filter(\.mine).map(\.key)
        Task { await conversation.toggleReaction(Reaktionen.schluessel(fuer: emoji, eigene: eigene), on: letzte) }
    }

    private var quickActions: some View {
        HStack(spacing: 2) {
            Reaktionsleiste(message: letzte, regel: reaktionsregel, kompakt: true,
                            onWaehlen: reagiere, onAlle: { zeigeAlle = true })
            Button { conversation.replyingTo = letzte } label: {
                Image(systemName: "arrowshape.turn.up.left").font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 24)
                    .background(Capsule().fill(Theme.bgElevated))
                    .overlay(Capsule().stroke(Theme.line))
            }
            .buttonStyle(QuickActionStyle())
            .help("Antworten")
            .accessibilityLabel("Antworten")
        }
    }

}

/// Composer text field for one room; it is rebuilt per room and owns focus state.
private struct ComposerFeld: View {
    @Environment(AppModel.self) private var model
    let conversation: ConversationModel
    let chat: ChatRaumStand
    let beiReturnSenden: () -> Void
    @FocusState private var focused: Bool
    @AppStorage(SmileyWandler.einstellungSchluessel) private var smileysAn = true
    private var eingabe: Eingabefeld { chat.eingabe }
    /// This field belongs to the chat the inbox has open. A scene without an open chat in the inbox counts as open.
    private var istOffenerChat: Bool { model.inbox.conversation.map { $0.roomID == chat.raum } ?? true }

    var body: some View {
        TextField("Nachricht schreiben …", text: Bindable(eingabe).text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            .lineLimit(1...8)
            .focused($focused)
            .background { ComposerGlitchMelder(eingabe: eingabe, fokus: focused) }
            // The field editor would take a dropped file itself and type its path.
            .onChange(of: focused) { _, aktiv in
                guard aktiv else { return }
                DispatchQueue.main.async {
                    guard let editor = ComposerTextfeld.fokussierterEditor() else { return }
                    editor.unregisterDraggedTypes()
                    ComposerTextfeld.merke(editor, raum: chat.raum)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            // One line is as tall as the 44 pt tiles; more lines grow the field upwards only.
            .frame(minHeight: 44)
            .background(GlitchForm(stufe: 6, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.bgElevated))
            .overlay(GlitchForm(stufe: 6, ruhig: RuhigeDarstellung.shared.istAktiv).stroke(Theme.line))
            .overlay(alignment: .trailing) { PufferPlatzhalter(eingabe: eingabe) }
            .accessibilityIdentifier("composer.field")
            .smileysUmwandeln(Bindable(eingabe).text, aktiv: smileysAn, feldFokussiert: focused,
                               beiReturnSenden: beiReturnSenden)
            // Escape leaves the edit mode and brings the draft back.
            .onExitCommand { if conversation.bearbeitung != nil { conversation.bearbeitenAbbrechen() } }
            // Not in `onAppear`: the field is not in the window yet and the list's search field would keep the focus.
            // Once per room, as before: a field that comes back after a recording does not take the keyboard.
            // And, after a click, not in the turn of the main run loop that shows the chat: moving the keyboard into
            // a new field cost 10 ms of that turn in the installed app (focus walk and AppKit's AutoFill check,
            // 17.11.2026). It follows in the next turn. Between two turns the loop may hand out a key first, and a
            // key without a field is lost: a chat opened from the keyboard, where the next key can follow at once,
            // takes the focus inside the turn as before.
            .task {
                guard !chat.feldHatteFokus else { return }
                chat.feldHatteFokus = true
                if NaechsteRunde.tasteLaeuft { await Task.yield() } else { await NaechsteRunde.warte() }
                // The user may have opened another chat while this field waited: its timeline is in front already,
                // and a key must not land in this chat's draft (`Wechselstaffel`).
                guard !Task.isCancelled, istOffenerChat else { return }
                focused = true
            }
            // Only the field of the open chat: for the turns after a switch this may still be the field of the chat
            // before (`Wechselstaffel`), and that one has given the keyboard up.
            .onReceive(NotificationCenter.default.publisher(for: .composerFokus)) { _ in
                if model.inbox.conversation?.roomID == chat.raum { focused = true }
            }
            // The composer asks for the keyboard (a chosen emoji, a reply, an edit) through the room's stand.
            .onChange(of: chat.fokusWunsch) { if istOffenerChat { focused = true } }
    }
}

/// The composer text fields that have taken the keyboard, each with its room, so the emoji picker writes into the
/// composer of its own chat only (not a search field) and can put the caret back behind what it inserted. Per field,
/// so two windows (or the same room in two windows) each keep theirs.
@MainActor
enum ComposerTextfeld {
    private static let felder = NSMapTable<NSTextField, NSString>.weakToStrongObjects()

    /// A caret the picker asked for, kept until the field has really taken the keyboard back: SwiftUI hands the
    /// focus over some turns later and the field selects all of its text then (#90). Only briefly, so a later click
    /// into the field keeps its own caret. Counted from the end of the text: a smiley shortcut before the caret that
    /// converts once the emoji follows it shortens the text in front, not behind.
    private static var offen: (vomEnde: Int, raum: String, bis: TimeInterval)?

    static func merke(_ editor: NSTextView, raum: String) {
        guard let feld = editor.delegate as? NSTextField else { return }
        felder.setObject(raum as NSString, forKey: feld)
        if let offen, offen.raum == raum, ProcessInfo.processInfo.systemUptime < offen.bis {
            setze(vomEnde: offen.vomEnde, in: editor)
        }
        offen = nil
    }

    /// The field editor that has just taken the keyboard: the key window's first, then any other window's. An app in
    /// the background has neither a key nor a main window, and its fields still take focus (#90).
    static func fokussierterEditor() -> NSTextView? {
        let fenster = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 } + NSApp.orderedWindows
        return fenster.lazy.compactMap { $0.firstResponder as? NSTextView }.first { $0.delegate is NSTextField }
    }

    /// The composer's field editor of this room, in whichever window holds it. Not the key window: that is the
    /// picker's popover while it is open, and there is none at all while the app is in the background.
    static func editor(raum: String) -> NSTextView? {
        let fenster = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 } + NSApp.orderedWindows
        return fenster.lazy.compactMap { $0.firstResponder as? NSTextView }.first { editor in
            guard let feld = editor.delegate as? NSTextField else { return false }
            return felder.object(forKey: feld) as String? == raum
        }
    }

    /// Puts the caret `vomEnde` UTF-16 units before the end, with no selection, once the field has the keyboard again.
    static func setzeMarke(vomEnde: Int, raum: String) {
        offen = (vomEnde, raum, ProcessInfo.processInfo.systemUptime + 1)
        guard let editor = editor(raum: raum) else { return }
        setze(vomEnde: vomEnde, in: editor)
    }

    private static func setze(vomEnde: Int, in editor: NSTextView) {
        let laenge = (editor.string as NSString).length
        editor.setSelectedRange(NSRange(location: max(0, laenge - vomEnde), length: 0))
        laborFolgen("marke vomEnde=\(vomEnde) auswahl=\(editor.selectedRange())")
    }
}

/// The next turn of the main run loop: what waits here runs after the turn that is running has drawn, and before
/// the loop sleeps. `Task.yield()` and `DispatchQueue.main.async` both still run inside the same turn.
@MainActor
enum NaechsteRunde {
    /// The event being handled is a key press (and not an old one that merely was the last event).
    static var tasteLaeuft: Bool {
        guard let ereignis = NSApp.currentEvent, ereignis.type == .keyDown else { return false }
        return ProcessInfo.processInfo.systemUptime - ereignis.timestamp < 1
    }

    /// Counts the turns of the main run loop, so a rule can hold a budget per turn (`Zeitleistenscheibe`).
    private(set) static var nummer = 0
    private static var zaehler: CFRunLoopObserver?

    /// Starts the count. One addition per wake-up of the main thread.
    static func zaehle() {
        guard zaehler == nil else { return }
        let neu = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, 0) { _, _ in
            MainActor.assumeIsolated { nummer &+= 1 }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), neu, .commonModes)
        zaehler = neu
    }

    /// Runs `arbeit` in a turn after the one that is running, from wherever it is called: also from a view's body,
    /// which SwiftUI runs just before the loop waits. An observer added there is not part of that pass, so the loop
    /// is woken once more and the observer fires at its next wait.
    static func danach(_ arbeit: @escaping @MainActor () -> Void) {
        let beobachter = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 0) { _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { arbeit() } }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), beobachter, .commonModes)
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    static func warte() async {
        await withCheckedContinuation { (weiter: CheckedContinuation<Void, Never>) in
            // Once, just before the loop would wait: everything the turn owed (SwiftUI's update, the commit) is
            // done by then. The block on the main queue wakes the loop again at once.
            let beobachter = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 0) { _, _ in
                DispatchQueue.main.async { weiter.resume() }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), beobachter, .commonModes)
        }
    }
}

private struct Composer: View {
    @Environment(AppModel.self) private var model
    @Bindable var conversation: ConversationModel
    /// The state of the room this composer writes into: its sheets and popovers, its attachment draft, its reply
    /// suggestions. The composer outlives a chat switch, so none of that is view state here (`ChatRaumStand`).
    @Bindable var chat: ChatRaumStand
    /// The field of this chat, owned by the room's stand so a drop or paste on the whole chat can take the text
    /// over as the caption. Sending, dictation and edit mode change its text through it (and the draft with it).
    /// The composer is given the object, not a binding to its text: such a binding compares as changed whenever the
    /// composer is looked at again, and that re-ran its whole body seven more times per chat switch (13.11.2026).
    private var eingabe: Eingabefeld { chat.eingabe }
    private var text: String {
        get { eingabe.text }
        nonmutating set { eingabe.text = newValue }
    }
    @GlitchFensterAktiv private var fensterAktiv
    @State private var jitterZaehler = 0
    /// The room's own engines; a chat switch cancels what runs in those of the chat that is left (`raumVerlassen`).
    private var recorder: VoiceRecorder { chat.recorder }
    private var dictation: DictationEngine { chat.dictation }
    @AppStorage("messingno.replySuggestions") private var replySuggestions = false
    @AppStorage(SmileyWandler.einstellungSchluessel) private var smileysAn = true

    /// Lab only: `MN_DEBUG_AUFNAHMELEISTE=1` shows the recording bar without a microphone, for a picture of its height.
    private static var laborAufnahmeleiste: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["MN_DEBUG_AUFNAHMELEISTE"] == "1"
        #else
        false
        #endif
    }

    /// An emoji from the picker goes where the caret stands, as typed. The popover is the key window meanwhile; the
    /// chat window keeps the composer's field editor with its selection. Without it (field not focused) at the end.
    /// Only the composer's own editor counts: an empty search field also matched an empty draft and took the emoji
    /// (#91). Returns how far the caret behind the emoji stands from the end of the text, in UTF-16 units.
    private func fuegeEin(_ symbol: String) -> Int {
        if let editor = ComposerTextfeld.editor(raum: conversation.roomID),
           editor.string == text {
            editor.insertText(symbol, replacementRange: editor.selectedRange())
            return (editor.string as NSString).length - editor.selectedRange().location
        }
        text += symbol
        return 0
    }

    /// Last message from someone else; reply suggestions refresh when it changes.
    private var lastIncoming: ChatMessage? { conversation.letzteEingehende }

    var body: some View {
        #if DEBUG
        let _ = SyncLaborZaehler.zaehle("composer")
        #endif
        let _ = Chatwechselmessung.koerper("composer")
        let _ = Chatwechselmessung.schritt("composer", raum: conversation.roomID)
        VStack(spacing: 6) {
            if let ziel = conversation.bearbeitung {
                BearbeitenLeiste(message: ziel, hinweis: conversation.bearbeitungsHinweis) {
                    conversation.bearbeitenAbbrechen()
                }
                .padding(.horizontal, 16)
            }
            if let reply = conversation.replyingTo {
                HStack {
                    Rectangle().fill(Theme.cyan).frame(width: 3)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Antwort an \(reply.senderName)").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.cyan)
                        Text(reply.body).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                        // Same source as the iPhone: a service without replies gets the quote in the text.
                        if let hinweis = conversation.antworthinweis {
                            Text(hinweis).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                                .lineLimit(2).accessibilityIdentifier("composer.antwort.hinweis")
                        }
                    }
                    .frame(minHeight: 34)
                    Spacer()
                    Button { conversation.replyingTo = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(Theme.textSecondary).accessibilityLabel("Antwort abbrechen")
                }
                // The bar is as tall as its text: the stripe takes any height offered and would push the chat away (#33).
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
            }
            if replySuggestions, !chat.suggestions.isEmpty, eingabe.istLeer {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles").font(.system(size: 11)).foregroundStyle(Theme.cyan)
                        ForEach(chat.suggestions, id: \.self) { s in
                            Button(s) { text = s; chat.fokusAnfragen() }
                                .buttonStyle(ChipStyle(isOn: false))
                                .accessibilityIdentifier("suggestion")
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            ForEach(model.inbox.preferences.scheduled(in: conversation.roomID)) { item in
                HStack(spacing: 8) {
                    Image(systemName: "clock.badge").foregroundStyle(Theme.cyan)
                    Text(item.text.isEmpty
                         ? "Geplant für \(item.sendAt.formatted(date: .abbreviated, time: .shortened)): Text nur auf dem Gerät, das sie geplant hat. Gesendet wird sie von dort."
                         : "Geplant für \(item.sendAt.formatted(date: .abbreviated, time: .shortened)): \(item.text)")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(2)
                    Spacer()
                    Button { model.inbox.preferences.cancelScheduled(item.id) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(Theme.textSecondary).accessibilityLabel("Geplante Nachricht löschen")
                }
                .padding(.horizontal, 16)
            }
            if let error = conversation.errorMessage {
                Text(error).font(.system(size: 12)).foregroundStyle(Theme.error).padding(.horizontal, 16)
            }
            if chat.micDenied {
                Text("Mikrofonzugriff nicht erlaubt. Systemeinstellungen → Datenschutz & Sicherheit → Mikrofon → Pling erlauben.")
                    .font(.system(size: 12)).foregroundStyle(Theme.error).padding(.horizontal, 16)
            }
            if let dictationError = dictation.errorText {
                Text(dictationError).font(.system(size: 12)).foregroundStyle(Theme.error).padding(.horizontal, 16)
            }
            HStack(alignment: .bottom, spacing: 8) {
                // No microphone where the service takes no voice message (`DienstSprachregeln`, #64).
                if conversation.sprachnachrichtErlaubt {
                    Button(action: toggleRecording) {
                        Image(systemName: recorder.isRecording ? "stop.fill" : "mic")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(recorder.isRecording ? Theme.error : Theme.textSecondary)
                    }
                    // Voice, camera and attachment are one tile: same shape, 44 pt, colour and baseline.
                    .buttonStyle(ComposerKnopfStil(rahmen: recorder.isRecording ? Theme.error : Theme.line))
                    .help(recorder.isRecording ? "Aufnahme verwerfen" : "Sprachnachricht aufnehmen")
                    .accessibilityLabel("Sprachnachricht")
                    .accessibilityIdentifier("composer.voice")
                }
                Button { chat.showCamera = true } label: {
                    Image(systemName: "camera").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(ComposerKnopfStil())
                .help("Kamera: Foto oder Video aufnehmen")
                .accessibilityLabel("Kamera")
                .accessibilityIdentifier("composer.camera")
                // The tile is the button itself now (hover and pressed included), and the entries open in a
                // popover: the borderless menu style drew no surface and no press feedback.
                Button { chat.showAnhang.toggle() } label: {
                    Image(systemName: "paperclip").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(ComposerKnopfStil())
                .help("Datei, Kontakt, Standort oder Umfrage senden")
                .accessibilityLabel("Anhang senden")
                .accessibilityIdentifier("composer.attach")
                .popover(isPresented: $chat.showAnhang, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        AnhangMenue(netzwerk: conversation.summary?.network ?? .matrix,
                                    bridge: model.inbox.chatActionFacts(conversation.roomID)?.bridge?.features,
                                    onDatei: { chat.showAnhang = false; pickAttachment() },
                                    onArt: { art in chat.showAnhang = false; oeffne(art) })
                            .buttonStyle(.borderless)
                    }
                    .padding(10)
                    .frame(width: 260, alignment: .leading)
                }
                if recorder.isRecording || Self.laborAufnahmeleiste {
                    HStack(spacing: 8) {
                        Circle().fill(Theme.error).frame(width: 8, height: 8)
                        Text("Aufnahme \(mmss(recorder.seconds))")
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                        Spacer(minLength: 4)
                        Button("Verwerfen") { recorder.cancel() }
                            .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        Button("Senden") { sendRecording() }
                            .buttonStyle(.borderedProminent).controlSize(.small).tint(Theme.cyan)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    // As tall as the tiles beside it (44 pt), like the field it replaces.
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bgElevated))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.error.opacity(0.6)))
                } else {
                    ComposerFeld(conversation: conversation, chat: chat, beiReturnSenden: submit)
                        // The one part of the composer that is rebuilt per room: the field with its focus, its
                        // editor, its key monitor and its smiley state. A field that stayed kept writing through
                        // the binding of a chat before, and typed text reached the draft of the wrong chat (lab
                        // „Wechsel mit Text“, 13.11.2026).
                        .id(conversation.roomID)
                }
                Button { chat.showEmoji.toggle() } label: {
                    Image(systemName: "face.smiling").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                // Emoji, GIF, dictation and schedule share the one-line field's 44 pt, so they stay centred on it and on the
                // recording bar.
                .frame(width: 30, height: 44)
                .help("Emoji einfügen")
                .accessibilityLabel("Emoji")
                .accessibilityIdentifier("composer.emoji")
                .popover(isPresented: $chat.showEmoji, arrowEdge: .bottom) {
                    EmojiPicker { symbol in
                        let vomEnde = fuegeEin(symbol)
                        // Close first: the popover is the key window until it is gone, and a focus wish before that
                        // left Return with the picker instead of the field.
                        chat.showEmoji = false
                        let raum = conversation.roomID
                        DispatchQueue.main.async {
                            chat.fokusAnfragen()
                            // The field selects all of its text when it takes the keyboard back; the caret belongs
                            // behind the emoji, with nothing selected (#90).
                            NaechsteRunde.danach {
                                ComposerTextfeld.setzeMarke(vomEnde: vomEnde, raum: raum)
                            }
                        }
                    } onClose: {
                        chat.showEmoji = false
                        chat.fokusAnfragen()
                    }
                }
                Button { chat.showGIF = true } label: {
                    Text("GIF").font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .frame(width: 34, height: 44)
                .help("GIF über GIPHY suchen")
                .accessibilityLabel("GIF suchen")
                .accessibilityIdentifier("composer.gif")
                .popover(isPresented: $chat.showGIF, arrowEdge: .bottom) {
                    // GIPHY is contacted first when this popover appears, never from ordinary typing.
                    GifPickerView(apiKey: GiphyKey.inBundle()) { url in
                        guard let kopie = AnhangEntwurf.kopie(url) else { return false }
                        let start = AnhangEntwurf.vorbereiten([kopie], text: text, aufraeumen: {
                            try? FileManager.default.removeItem(at: kopie)
                        })
                        // The popover closes first; the preview is a sheet of its own.
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(350))
                            // The reader moved on meanwhile: no sheet will show the copy, so it goes back.
                            guard !chat.istVerlassen else { return start.entwurf.freigeben() }
                            chat.composerAnhangText = start.unterschrift
                            chat.composerAnhang?.freigeben()
                            chat.composerAnhang = start.entwurf
                        }
                        return true
                    }
                }
                Button(action: toggleDictation) {
                    Image(systemName: dictation.isDictating ? "stop.circle.fill" : "text.bubble")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(dictation.isDictating ? Theme.error : Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .frame(width: 30, height: 44)
                .help(dictation.isDictating ? "Diktat beenden" : "Diktieren (Text statt Audio)")
                .accessibilityLabel("Diktieren")
                .accessibilityIdentifier("composer.dictate")
                Menu {
                    ForEach(ScheduleOption.all, id: \.title) { option in
                        Button(option.title) { schedule(at: option.date()) }
                    }
                } label: {
                    Image(systemName: "clock").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .frame(width: 30, height: 44)
                .disabled(eingabe.istLeer || conversation.bearbeitung != nil)
                .help("Später senden")
                .accessibilityLabel("Später senden")
                .accessibilityIdentifier("composer.schedule")
                Button(action: submit) {
                    Image(systemName: conversation.bearbeitung == nil ? "arrow.up" : "checkmark")
                        .font(.system(size: 15, weight: .heavy)).foregroundStyle(Theme.onAccent)
                        .frame(width: 38, height: 38)
                        .background(GlitchForm(stufe: 6, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.cyan))
                        .glitchJitter(bei: jitterZaehler)
                }
                .buttonStyle(.plain)
                .opacity(eingabe.istLeer ? 0.45 : 1).accessibilityHidden(eingabe.istLeer)
                .accessibilityLabel(conversation.bearbeitung == nil ? "Senden" : "Änderung senden")
                .accessibilityIdentifier("composer.send")
            }
            .padding(.horizontal, 16)
        }
        .padding(.top, 8).padding(.bottom, 14)
        .sheet(isPresented: $chat.showCamera) {
            MacCameraSheet(conversation: conversation)
        }
        .sheet(item: $chat.composerAnhang) { entwurf in
            AnhangUnterschriftBlatt(entwurf: entwurf, text: $chat.composerAnhangText) { rest, caption in
                // The text as it stood when the send started: anything typed during the upload must survive.
                let gesendet = text
                Task {
                    var ergebnisse: [Bool] = []
                    for (index, url) in rest.urls.enumerated() {
                        ergebnisse.append(await conversation.sendAttachment(
                            url, caption: AnhangSenden.unterschrift(fuer: index, von: rest.urls.count, caption)))
                    }
                    rest.freigeben()
                    // Only a real send empties the composer; a failed upload keeps the text (AnhangSenden).
                    if AnhangSenden.eingabefeldLeeren(
                        nach: ergebnisse,
                        unterschrift: AnhangSenden.unterschrift(fuer: rest.urls.count - 1, von: rest.urls.count,
                                                                caption),
                        gesendet: gesendet, aktuell: text) { leereNachSenden() }
                }
            }
        }
        .sheet(isPresented: $chat.showKontakt) {
            KontaktSendenAnsicht { karte in await conversation.sendContact(karte) }
        }
        .sheet(isPresented: $chat.showStandort) {
            StandortSendenAnsicht { punkt, text in await conversation.sendLocation(punkt, beschreibung: text) }
        }
        // A-41: "Standort senden" from a shortcut opens the same sheet, already asking for the position once.
        // Whether that sheet is open is state of its modifier, so it hangs on a view of its own that changes with
        // the room.
        .background {
            Color.clear.kurzbefehlStandort(roomID: conversation.roomID) { punkt, text in
                await conversation.sendLocation(punkt, beschreibung: text)
            }
            .id(conversation.roomID)
        }
        .sheet(isPresented: $chat.showUmfrage) {
            UmfrageErstellenAnsicht(netzwerk: conversation.summary?.network ?? .matrix,
                                    bridge: model.inbox.chatActionFacts(conversation.roomID)?.bridge?.features) { frage, optionen, mehrfach, verdeckt in
                await conversation.createPoll(frage: frage, optionen: optionen, mehrfach: mehrfach, verdeckt: verdeckt)
            }
        }
        .onDisappear { recorder.cancel(); dictation.cancel(); conversation.stopTyping() }
        // The composer stays for the next chat. What its end did for the chat it leaves happens here.
        .onChange(of: RaumMarke(modell: conversation, stand: chat)) { alt, _ in raumVerlassen(alt) }
        // Only a running dictation writes: a result after the send or the stop belongs to text that already left.
        .onChange(of: dictation.transcript) { eingabe.diktat(dictation.transcript) }
        .onChange(of: conversation.replyingTo) { chat.fokusAnfragen() }
        // Edit mode borrows the field: the draft waits aside and comes back when the edit is sent or cancelled.
        .onChange(of: conversation.bearbeitung?.id) { _, id in
            if id != nil, let ziel = conversation.bearbeitung {
                eingabe.bearbeitungBeginnt(ziel.body)
                chat.fokusAnfragen()
            } else if eingabe.bearbeitungEndet() {
                _ = dictation.stop()
            }
        }
        // The field saves its draft and reports typing itself (`Eingabefeld`); editing a sent message is no typing
        // signal. No `onChange(of: text)` here: reading the text in the body re-ran the composer on every key.
        .task(id: conversation.roomID) {
            eingabe.beimTippen = { [weak conversation] in conversation?.noteTyping() }
        }
        .task(id: lastIncoming?.id) {
            chat.suggestions = []
            guard replySuggestions, let incoming = lastIncoming, OnDeviceAI.isAvailable else { chat.suggestions = []; return }
            try? await Task.sleep(for: .milliseconds(600)) // not while scrolling through history
            guard !Task.isCancelled else { return }
            chat.suggestions = (try? await OnDeviceAI.replySuggestions(Array(conversation.transcriptLines.suffix(12)),
                                                                  incomingSender: incoming.senderName,
                                                                  incoming: incoming.body)) ?? []
        }
    }

    private func pickAttachment() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        guard !urls.isEmpty else { return }
        // The typed text becomes the caption, not a cleared field (AnhangStart).
        let start = AnhangEntwurf.vorbereiten(urls, text: text)
        chat.composerAnhangText = start.unterschrift
        chat.composerAnhang?.freigeben()
        chat.composerAnhang = start.entwurf
    }

    /// What this room's service does with a contact, a place or a poll; the menu shows the same rule as the card.
    private func oeffne(_ art: TeilenArt) {
        switch art {
        case .kontakt: chat.showKontakt = true
        case .standort: chat.showStandort = true
        case .umfrage: chat.showUmfrage = true
        }
    }

    /// The chat left the screen while this composer stays: its typing signal ends, and its recording or dictation
    /// is thrown away, as when the composer itself went away.
    private func raumVerlassen(_ alt: RaumMarke) {
        alt.modell.stopTyping()
        alt.stand.recorder.cancel()
        alt.stand.dictation.cancel()
    }

    private func toggleRecording() {
        if recorder.isRecording { recorder.cancel(); return }
        chat.micDenied = false
        Task {
            if await recorder.start() == false { chat.micDenied = true }
            // The permission question outlasted the chat: nothing records into the next one.
            if chat.istVerlassen { recorder.cancel() }
        }
    }

    private func sendRecording() {
        guard let (url, duration) = recorder.stop() else { return }
        Task { await conversation.sendVoice(url, duration: duration) }
    }

    private func toggleDictation() {
        if dictation.isDictating {
            eingabe.diktatEndet(dictation.stop())
            chat.fokusAnfragen()
            return
        }
        eingabe.diktatBeginnt()
        Task {
            if await dictation.start() == false { eingabe.diktatAbgebrochen() }
            // The permission question outlasted the chat: nothing dictates into the next one.
            if chat.istVerlassen { dictation.cancel() }
        }
    }

    private func mmss(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func schedule(at date: Date) {
        let message = SmileyFeld.sendetext(text, aktiv: smileysAn, editor: ComposerTextfeld.editor(raum: chat.raum))
        let gesendet = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !gesendet.isEmpty else { return }
        leereNachSenden()
        model.inbox.scheduleMessage(gesendet, in: conversation.roomID, at: date)
    }

    /// The message left the composer: field and draft are empty at once, and a dictation that still runs ends here.
    /// Its recogniser reports again after the send; that result brought the sent text back (13.11.2026).
    private func leereNachSenden() {
        if eingabe.gesendet() { _ = dictation.stop() }
        if let editor = ComposerTextfeld.editor(raum: chat.raum), !editor.hasMarkedText(), !editor.string.isEmpty {
            SmileyFeld.zeigeLeerenEntwurf(in: editor)
        }
    }

    private func submit() {
        // Check the room and live text here. After a paste the button's rendered state can still be stale.
        guard model.inbox.conversation.map({ $0.roomID == chat.raum }) ?? true else { return }
        // Sending counts as a word boundary: a trailing `:)` turns into an emoji too.
        let message = SmileyFeld.sendetext(text, aktiv: smileysAn, editor: ComposerTextfeld.editor(raum: chat.raum))
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let ziel = conversation.bearbeitung {
            // Edit mode ends only after a successful edit; the field then gets its draft back through `onChange`.
            // On a failure (window over, refused) the typed text stays in the field with the notice.
            Task { await conversation.bearbeite(ziel, text: message) }
            return
        }
        leereNachSenden()
        let effekt = GlitchSystem.shared.gesendet(fensterLebendig: fensterAktiv)
        if effekt.ankunft { chat.sendeErwartet = true }
        if effekt.jitter { jitterZaehler += 1 }
        Task { await conversation.send(message) }
    }
}

/// Loads an image thumbnail lazily through the Matrix media API; an animated GIF plays while the row is visible.
private struct Thumbnail: View {
    let message: ChatMessage
    let conversation: ConversationModel
    var maxSize: CGFloat = 280
    @Environment(MedienAuswahl.self) private var medien: MedienAuswahl?

    var body: some View {
        ChatBildAnsicht(message: message, conversation: conversation, maxSize: maxSize,
                        fallbackSize: CGSize(width: 200, height: 140),
                        accessibilityLabel: "Bild öffnen") {
            medien?.oeffnen(message, in: conversation)
        }
    }
}

/// Zeigt beim Ziehen, dass der Chat die Datei annimmt.
private struct DropHinweis: View {
    var body: some View {
        ZStack {
            Theme.bgBase.opacity(0.75)
            Label("Zum Senden loslassen", systemImage: "paperclip")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
        }
        .overlay(Rectangle().strokeBorder(Theme.cyan, lineWidth: 2))
        .allowsHitTesting(false)
    }
}

/// Apple's on-device translation popover.
private struct TranslatePresentation: ViewModifier {
    @Binding var isPresented: Bool
    let text: String

    func body(content: Content) -> some View {
        content.translationPresentation(isPresented: $isPresented, text: text)
    }
}

/// Combined scroll-geometry snapshot for `TimelineView` so SwiftUI evaluates one observer per frame instead of four.
private struct TimelineScrollGeometrie: Equatable {
    let unten: CGFloat
    let ungefuellt: Bool
    let gefuellt: Bool
    let lage: ChatFolgen.Lage

    init(_ geometrie: ScrollGeometry) {
        unten = geometrie.contentSize.height - geometrie.visibleRect.maxY
        ungefuellt = ChatSichtbarkeit.aelterLaden(nutzerRollt: false, inhalt: geometrie.contentSize.height,
                                                  sichtbar: geometrie.visibleRect.height)
        gefuellt = geometrie.visibleRect.height > 0 && geometrie.contentSize.height > geometrie.visibleRect.height
        lage = ChatFolgen.Lage(geometrie)
    }
}

/// Isolated placeholder overlay so `ComposerFeld.body` never reads `eingabe.text`; updates only on blank↔non-blank.
private struct PufferPlatzhalter: View {
    let eingabe: Eingabefeld

    var body: some View {
        if eingabe.istLeer {
            HStack(spacing: 2) {
                Text("PUFFER").font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.textSecondary)
                GlitchCursor()
            }
            .padding(.trailing, 12).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Isolated observer for `.glitchEingabefeld` so typing does not re-evaluate `ComposerFeld`'s chrome (`GlitchForm`, focus).
private struct ComposerGlitchMelder: View {
    let eingabe: Eingabefeld
    let fokus: Bool

    var body: some View {
        Color.clear.glitchEingabefeld(fokus: fokus, text: eingabe.text)
    }
}

#if DEBUG
/// Lab only: reports a row's laid-out height. Hover must not change it; the log line appears only when it moves.
private struct ZeilenhoeheSonde: View {
    let zeile: String

    var body: some View {
        GeometryReader { geometrie in
            Color.clear
                .onAppear { melde(geometrie.size.height) }
                .onChange(of: geometrie.size.height) { _, neu in melde(neu) }
        }
    }

    private func melde(_ hoehe: CGFloat) {
        if HoverMessung.rahmenMelden {
            print("hover.zeile \(zeile) hoehe=\(Int(hoehe)) t=\(Int(Date().timeIntervalSince1970 * 1000))")
        }
    }
}
#endif

/// Hit shape of a message row: the row, plus the corner button's rectangle while that button shows (#29).
private nonisolated struct ZeilenTreffer: Shape {
    /// The row's coordinate space, in which the corner button reports its frame.
    static let raum = "nachrichtenzeile"
    var knopf: CGRect?

    func path(in rect: CGRect) -> Path {
        var pfad = Path(rect)
        if let knopf { pfad.addRect(knopf) }
        return pfad
    }
}

/// The bar's fixed width and its small inset from the bubble's top edge.
private enum SchwebendeLeisteMass {
    static let breite: CGFloat = 224
    static let rand: CGFloat = 2
}

/// The measured widths of one message row. A reference the bubble's body never reads: the widths arrive after the
/// first layout, and as the bubble's own state they ran its whole body a second time for every row of a chat that
/// opens (13.11.2026). Only `Leistenplatz` reads them.
@MainActor @Observable
private final class Zeilenmasse {
    /// Laid-out width of the bubble.
    var blasenBreite: CGFloat = 0
    /// Width of the whole row: the bar goes beside the bubble when the rest of the row holds it.
    var zeilenBreite: CGFloat = 0
}

/// The hover controls at their place: the bar beside the bubble when the row has room, else the corner button; never
/// on text (`Leistenort`).
private struct Leistenplatz<Leiste: View, Knopf: View>: View {
    let masse: Zeilenmasse
    let eigen: Bool
    @ViewBuilder var leiste: Leiste
    @ViewBuilder var knopf: Knopf

    var body: some View {
        if Leistenort.ort(blasenBreite: masse.blasenBreite, zeilenBreite: masse.zeilenBreite) == .seitlich {
            leiste
                .padding(.top, SchwebendeLeisteMass.rand)
                .offset(x: Leistenort.seitenVersatz(eigen: eigen))
        } else {
            knopf
                .offset(Leistenort.knopfVersatz(blasenBreite: masse.blasenBreite, zeilenBreite: masse.zeilenBreite,
                                                eigen: eigen))
        }
    }
}

private struct SchwebendeLeiste<Inhalt: View>: View {
    let zeile: String
    let conversation: ConversationModel
    var breite: CGFloat = SchwebendeLeisteMass.breite
    @ViewBuilder var inhalt: Inhalt

    var body: some View {
        if conversation.zeilenauswahl.aktiv == zeile {
            #if DEBUG
            let _ = HoverMessung.zaehleLeiste()
            let _ = Self.meldeSichtbar(zeile)
            #endif
            // Moving from the bubble onto its bar leaves the bubble's tracking area; the shared holder keeps it
            // alive and lets it go after the grace (HoverLeisteHalter).
            HoverLeisteHalter(zeile: zeile, conversation: conversation) {
                inhalt
                    .frame(width: breite)
                    #if DEBUG
                    .onAppear { HoverMessung.leisteErschienen(zeile) }
                    .onDisappear { HoverMessung.leisteVerschwunden(zeile) }
                    #endif
                    #if DEBUG
                    .background(GeometryReader { g in
                        Color.clear.onAppear {
                            if ProcessInfo.processInfo.environment["MN_DEBUG_HOVER"] == "1" {
                                print("hover.leisteRahmen \(zeile) \(g.frame(in: .global))")
                            }
                        }
                    })
                    #endif
            }
        }
    }

    /// Lab only: names the row whose bar was just built, so a run can show that exactly one exists and when.
    private static func meldeSichtbar(_ zeile: String) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MN_DEBUG_HOVER"] == "1" {
            // Same monotonic clock as `hover.zeiger`, so the 350 ms and the grace can be read from the log.
            print("hover.leiste=\(zeile) t=\(Int(ProcessInfo.processInfo.systemUptime * 1000))")
        }
        #endif
    }
}

private struct QuickActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { QuickBody(configuration: configuration) }
    private struct QuickBody: View {
        let configuration: ButtonStyle.Configuration
        @State private var hovered = false
        var body: some View {
            configuration.label
                .foregroundStyle(Theme.textPrimary)
                .background(Circle().fill(hovered ? Theme.hover : .clear))
                .scaleEffect(configuration.isPressed ? 0.9 : (hovered ? 1.12 : 1))
                .onHover { hovered = $0 }
                .animation(.spring(response: 0.2, dampingFraction: 0.6), value: hovered)
        }
    }
}

#if DEBUG
/// Lab measurement for the hover check: counts message bodies and bars that are actually built, so a hover proves it
/// re-renders only the old and the new row. Inert unless `MN_HOVER_MESSEN=1`.
enum HoverMessung {
    @MainActor static let aktiv = ProcessInfo.processInfo.environment["MN_HOVER_MESSEN"] == "1"
    static let rahmenMelden = ProcessInfo.processInfo.environment["MN_DEBUG_HOVER"] == "1"
    @MainActor static var bubble = 0
    @MainActor static var leiste = 0
    /// Rows with a bar on screen right now, and the most that were ever on screen at once. The second value must
    /// stay 1: a hover may never show two bars. Keyed by row, so a re-render of the same bar is not a second one.
    @MainActor static var sichtbar: Set<String> = []
    @MainActor static var gleichzeitigMax = 0
    /// Last scroll geometry; hover must leave both values unchanged.
    @MainActor static var versatz: CGFloat = 0
    @MainActor static var inhalt: CGFloat = 0

    @MainActor static func zaehleBubble() {
        if aktiv { bubble += 1 }
    }

    @MainActor static func zaehleLeiste() {
        if aktiv { leiste += 1 }
    }

    @MainActor static func leisteErschienen(_ zeile: String) {
        guard aktiv else { return }
        sichtbar.insert(zeile)
    }

    @MainActor static func leisteVerschwunden(_ zeile: String) {
        guard aktiv else { return }
        sichtbar.remove(zeile)
    }

    @MainActor static func drucke() {
        guard aktiv else { return }
        // Sampled every two seconds: a view swapped in the same update is not a second visible bar.
        gleichzeitigMax = max(gleichzeitigMax, sichtbar.count)
        print("hover.messung bubbles=\(bubble) leisten=\(leiste) gleichzeitig=\(sichtbar.count) max=\(gleichzeitigMax) versatz=\(Int(versatz)) inhalt=\(Int(inhalt))")
        bubble = 0
        leiste = 0
    }
}
#endif

struct ScheduleOption {
    let title: String
    let date: () -> Date
    static let all: [ScheduleOption] = [
        .init(title: "In 1 Stunde") { Date().addingTimeInterval(3600) },
        .init(title: "Heute 18:00") { Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 18), matchingPolicy: .nextTime) ?? Date() },
        .init(title: "Morgen 8:00") { Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 8), matchingPolicy: .nextTime) ?? Date() },
        .init(title: "Montag 8:00") { Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 8, weekday: 2), matchingPolicy: .nextTime) ?? Date() },
    ]
}


/// All media messages of a chat in a grid; every kind opens in the shared viewer.
struct MediaGalleryView: View {
    let conversation: ConversationModel
    /// Its own selection: the gallery is a sheet of the chat, and the viewer opens as a second sheet
    /// above it. Sharing the chat's selection would try to present from an already presenting view.
    @State private var medien = MedienAuswahl()
    @Environment(\.dismiss) private var dismiss

    private var media: [ChatMessage] {
        conversation.rows.compactMap { row in
            guard case .message(let message) = row else { return nil }
            switch message.kind {
            case .image, .video, .file, .audio: return message
            default: return nil
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Medien").font(.system(size: 18, weight: .bold))
                Text("\(media.count)").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                Spacer()
                Button("Schließen") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if media.isEmpty {
                Text("Keine Medien in diesem Chat.").foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                        ForEach(media) { message in
                            GalleryCell(message: message, conversation: conversation)
                        }
                    }
                }
            }
        }
        .padding(16).frame(width: 760, height: 600).background(Theme.bgBase)
        .environment(medien)
        .background {
            Color.clear.sheet(isPresented: Binding(get: { medien.istOffen },
                                                   set: { offen in if !offen { medien.schliessen() } }),
                              onDismiss: { BildKopieUebergabe.shared.praesentationZu() }) {
                MedienBetrachterMac(auswahl: medien)
            }
        }
    }
}

private struct GalleryCell: View {
    let message: ChatMessage
    let conversation: ConversationModel
    @Environment(MedienAuswahl.self) private var medien: MedienAuswahl?
    @State private var data: Data?

    private var fileName: String {
        switch message.kind {
        case .image(let n), .video(let n), .file(let n), .audio(let n): n
        default: ""
        }
    }
    private var isImage: Bool { if case .image = message.kind { return true }; return false }
    private var icon: String {
        switch message.kind {
        case .video: "play.rectangle"
        case .audio: "waveform"
        case .file: "doc"
        default: "photo"
        }
    }

    var body: some View {
        Button { medien?.oeffnen(message, in: conversation) } label: {
            ZStack {
                if let data, let image = NSImage(data: data) {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    RoundedRectangle(cornerRadius: 8).fill(Theme.bgElevated)
                        .overlay(Image(systemName: icon).font(.title2).foregroundStyle(Theme.textSecondary))
                }
            }
            .frame(width: 120, height: 120).clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("galerie.medium")
        .task(id: "\(message.id)-\(conversation.medienStand(fuer: message.id))") { if isImage { data = await conversation.thumbnail(for: message.id) } }
    }
}

/// Room picker for forwarding a message (text or attachment); only the picked room receives anything.
struct ForwardPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let message: ChatMessage
    let conversation: ConversationModel
    @State private var query = ""

    private var rooms: [RoomSummary] {
        let all = model.inbox.rooms.filter { !$0.isInvite }
        guard !query.isEmpty else { return Array(all.prefix(40)) }
        return all.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Weiterleiten an").font(.system(size: 18, weight: .bold))
            TextField("Chat suchen", text: $query).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(rooms) { room in
                        Button {
                            Task { await conversation.weiterleiten(message, an: room.id, ueber: model.inbox) }
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                RoomAvatar(roomID: room.id, name: room.displayName, size: 28)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(room.displayName).font(.system(size: 13, weight: .semibold))
                                    Text(room.network.displayName).font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            HStack { Spacer(); Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(16).frame(width: 420, height: 480).background(Theme.bgBase)
    }
}


/// Compact profile sheet: avatar, name, network and member count for the open chat.
struct ProfileSheet: View {
    @Environment(\.dismiss) private var dismiss
    let summary: RoomSummary?
    let roomID: String

    var body: some View {
        VStack(spacing: 14) {
            RoomAvatar(roomID: roomID, name: summary?.name ?? "?", size: 96)
            Text(summary?.name ?? roomID).font(.system(size: 18, weight: .bold))
            VStack(spacing: 4) {
                Text(summary?.network.displayName ?? "Matrix").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.cyan)
                if let count = summary?.memberCount, count > 0 {
                    Text("\(count) Mitglieder").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
                if summary?.isEncrypted == true {
                    Label("Ende-zu-Ende verschlüsselt", systemImage: "lock.fill")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                if summary?.isGroup == true {
                    Label("Gruppe", systemImage: "person.3.fill").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
            Text(roomID).font(.system(size: 9)).foregroundStyle(Theme.textSecondary).textSelection(.enabled)
            Button("Schließen") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(24).frame(width: 320).background(Theme.bgBase)
    }
}


// MARK: - Kamera (macOS)

/// Live camera sheet: takes a photo or records a video and sends it into the open chat.
struct MacCameraSheet: View {
    let conversation: ConversationModel
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var mode: Mode = .photo
    @State private var recording = false
    @State private var controller = MacCameraController()

    enum Mode { case photo, video }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Kamera").font(.system(size: 17, weight: .bold))
                Spacer()
                Picker("", selection: $mode) {
                    Text("Foto").tag(Mode.photo)
                    Text("Video").tag(Mode.video)
                }
                .pickerStyle(.segmented).frame(width: 160)
                .disabled(recording || controller.busy)
            }
            CameraPreview(session: controller.session)
                .frame(width: 640, height: 440)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay {
                    if controller.busy {
                        ProgressView().padding(10).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            HStack(spacing: 12) {
                if let error { Text(error).font(.system(size: 12)).foregroundStyle(Theme.error) }
                Spacer()
                Button("Schließen") { controller.stop(); dismiss() }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("camera.close")
                if mode == .photo {
                    Button("Foto aufnehmen") { capturePhoto() }
                        .buttonStyle(.borderedProminent).tint(Theme.cyan)
                        .disabled(recording || controller.busy)
                        .accessibilityIdentifier("camera.photo")
                } else {
                    Button(recording ? "Aufnahme stoppen" : "Video aufnehmen") {
                        recording ? stopVideo() : startVideo()
                    }
                    .buttonStyle(.borderedProminent).tint(recording ? Theme.error : Theme.cyan)
                    .disabled(controller.busy)
                    .accessibilityIdentifier("camera.video")
                }
            }
        }
        .padding(16).frame(width: 672).background(Theme.bgBase)
        .onAppear { controller.start { error = $0 } }
        .onDisappear { controller.stop() }
    }

    private func capturePhoto() {
        controller.capturePhoto { url, message in
            if let url { Task { await conversation.sendAttachment(url) } }
            if let message { error = message }
        }
    }

    private func startVideo() {
        controller.startVideo { url, message in
            if let url { Task { await conversation.sendAttachment(url) } }
            if let message { error = message }
            recording = false
        }
        recording = true
    }

    private func stopVideo() {
        controller.stopVideo()
    }
}

/// Wraps the AVCaptureSession for SwiftUI.
private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer = layer
        view.wantsLayer = true
        mirror(layer)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let layer = nsView.layer as? AVCaptureVideoPreviewLayer { mirror(layer) }
    }

    /// Front cameras show a mirrored preview like FaceTime and WhatsApp.
    private func mirror(_ layer: AVCaptureVideoPreviewLayer) {
        guard let connection = layer.connection, connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = AVCaptureDevice.default(for: .video)?.position == .front
    }
}

/// Photo and video capture on a local AVCaptureSession; files stay in the temp directory.
@Observable
final class MacCameraController: NSObject, AVCapturePhotoCaptureDelegate, AVCaptureFileOutputRecordingDelegate {
    @ObservationIgnored let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private var photoCompletion: ((URL?, String?) -> Void)?
    private var videoCompletion: ((URL?, String?) -> Void)?
    private var configured = false
    var busy = false

    func start(onError: @escaping (String) -> Void) {
        guard !configured else { session.startRunning(); return }
        guard let device = AVCaptureDevice.default(for: .video) else {
            onError("Keine Kamera gefunden.")
            return
        }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            session.beginConfiguration()
            session.sessionPreset = .high
            if session.canAddInput(input) { session.addInput(input) }
            if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
            if session.canAddOutput(movieOutput) { session.addOutput(movieOutput) }
            session.commitConfiguration()
            configured = true
            session.startRunning()
        } catch {
            onError("Kamera konnte nicht gestartet werden: \(error.localizedDescription)")
        }
    }

    func stop() {
        if session.isRunning { session.stopRunning() }
    }

    func capturePhoto(_ completion: @escaping (URL?, String?) -> Void) {
        guard !busy else { return } // the second click of a double click: the button is disabled only after it
        guard configured else { completion(nil, "Kamera nicht bereit."); return }
        busy = true
        photoCompletion = completion
        let settings = AVCapturePhotoSettings()
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    func startVideo(_ completion: @escaping (URL?, String?) -> Void) {
        guard configured else { completion(nil, "Kamera nicht bereit."); return }
        videoCompletion = completion
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("video-\(UUID().uuidString).mov")
        movieOutput.startRecording(to: url, recordingDelegate: self)
    }

    func stopVideo() {
        if movieOutput.isRecording { movieOutput.stopRecording() }
    }

    // AVFoundation calls both delegates on its own queue; the completions stay on the main actor.
    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let ergebnis = Self.gespeichertesFoto(photo, error: error)
        Task { @MainActor in
            busy = false
            photoCompletion?(ergebnis.url, ergebnis.fehler)
            photoCompletion = nil
        }
    }

    nonisolated private static func gespeichertesFoto(_ photo: AVCapturePhoto, error: Error?) -> (url: URL?, fehler: String?) {
        if let error { return (nil, "Foto fehlgeschlagen: \(error.localizedDescription)") }
        guard let data = photo.fileDataRepresentation() else { return (nil, "Foto konnte nicht gespeichert werden.") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("foto-\(UUID().uuidString).jpg")
        do {
            try data.write(to: url)
            return (url, nil)
        } catch {
            return (nil, "Foto konnte nicht gespeichert werden.")
        }
    }

    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                                from connections: [AVCaptureConnection], error: Error?) {
        let fehler = error.map { "Video fehlgeschlagen: \($0.localizedDescription)" }
        Task { @MainActor in
            videoCompletion?(fehler == nil ? outputFileURL : nil, fehler)
            videoCompletion = nil
        }
    }
}


// MARK: - Status-Feed

/// Read-only story feed for WhatsApp status rooms: large media, sender and time, no composer.
struct StoryFeedView: View {
    @Environment(AppModel.self) private var model
    let conversation: ConversationModel
    /// The story this opening starts at, decided once from the seen state. Marking the feed seen on appearance must
    /// not move the target out from under the scroll.
    @State private var startID: String?
    /// Whether `startID` was decided. Empty = still undecided; a decided `nil` means "everything seen, newest".
    @State private var zielBekannt = false
    /// The reader's own scroll wins at once; a late picture height must not pull the feed back.
    @State private var nutzerRollt = false
    @State private var geoeffnet = Date()

    private var stories: [ChatMessage] {
        // One rule with the list preview (#66): a text status is a story too.
        conversation.rows.compactMap { row in
            guard case .message(let message) = row, StatusStoryState.istStory(message.kind) else { return nil }
            return message
        }
    }

    /// Row ids in timeline order (oldest first). The scroll target is one of these, the same value the card's `.id`
    /// carries, so the jump cannot miss its row.
    private var storyIDs: [String] { stories.map(\.id) }
    private var storyEventIDs: [String?] { stories.map(\.eventID) }

    /// Opening the feed is seeing the stories: the local store remembers the loaded events, the list loses its
    /// "neu" mark. Kept beside the read receipt so both happen on the same visible action.
    private func markiereGesehen() {
        let ids = stories.map { $0.eventID ?? $0.id }
        guard !ids.isEmpty else { return }
        #if DEBUG
        if ProcessInfo.processInfo.environment["MN_LABOR_STARTPOSITION"] != nil {
            print("labor.sehen raum=\(conversation.roomID) erste=\(ids.first ?? "-") letzte=\(ids.last ?? "-") anzahl=\(ids.count) gesehen=\(model.inbox.labStatusSeenCount)")
        }
        #endif
        model.inbox.markStatusSeen(roomID: conversation.roomID, eventIDs: ids)
    }

    /// A scroll phase that the reader caused. A programmatic `scrollTo` reports `.animating` and must not count as an
    /// own gesture, or the opening jump would cancel itself.
    private func nutzergeste(_ phase: ScrollPhase) -> Bool {
        switch phase {
        case .tracking, .interacting: return true
        default: return false
        }
    }

    /// The feed opens at its first unseen story, or at its newest one when nothing is unseen. A picture or video only
    /// gets its height once it is loaded, so a single scroll would leave the feed at the top of a list that grows
    /// afterwards. The opening therefore repeats over the next frames and on every content height change in its short
    /// window; after that the reader decides, and any own scroll ends it at once.
    private func springe(_ proxy: ScrollViewProxy) {
        guard StatusStoryState.darfSpringen(nutzerRollt: nutzerRollt, geoeffnet: geoeffnet) else { return }
        let zielID = zielBekannt ? startID : nil
        let ziel = zielID ?? "story-bottom"
        let anker: UnitPoint = zielID == nil ? .bottom : .top
        #if DEBUG
        // Lab only: which story the feed really starts at, as numbers and an invented id, no content.
        if ProcessInfo.processInfo.environment["MN_LABOR_STARTPOSITION"] != nil {
            let stelle = zielID.flatMap { id in stories.firstIndex { $0.id == id } }
            let ereignis = stelle.map { stories[$0].eventID ?? "-" } ?? "-"
            print("labor.story raum=\(conversation.roomID) ziel=\(zielID ?? "ende") ereignis=\(ereignis) index=\(stelle.map { $0 + 1 } ?? 0) stories=\(stories.count)")
        }
        #endif
        Task { @MainActor in
            for _ in 0..<4 {
                guard StatusStoryState.darfSpringen(nutzerRollt: nutzerRollt, geoeffnet: geoeffnet) else { return }
                proxy.scrollTo(ziel, anchor: anker)
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    /// Decides the start with a proved read state. Until a seen story sits above the target or the history start is
    /// reached, the feed keeps loading older stories and stays at its newest; it never treats the top of the loaded
    /// window as the first unseen story. A bounded number of pages keeps a huge unseen tail from paging forever; then
    /// it opens at the newest story, as the chat rule does.
    private func entscheide(_ proxy: ScrollViewProxy) async {
        guard !zielBekannt, !nutzerRollt else { return }
        var seiten = 0
        let warten = Date().addingTimeInterval(10)
        while stories.isEmpty, !nutzerRollt, Date() < warten {
            try? await Task.sleep(for: .milliseconds(60))
        }
        let frist = Date().addingTimeInterval(120)
        while !nutzerRollt, Date() < frist {
            let entscheidung = model.inbox.statusStartposition(zeilen: storyIDs, ereignisse: storyEventIDs,
                                                               reachedStart: conversation.reachedStart)
            #if DEBUG
            if ProcessInfo.processInfo.environment["MN_LABOR_STARTPOSITION"] != nil {
                print("labor.entscheidung raum=\(conversation.roomID) erste=\(storyEventIDs.first ?? "-") letzte=\(storyEventIDs.last ?? "-") anzahl=\(storyIDs.count) gesehen=\(model.inbox.labStatusSeenCount) anfang=\(conversation.reachedStart ? 1 : 0) entscheidung=\(entscheidung)")
            }
            #endif
            switch entscheidung {
            case .ziel(let id):
                startID = id
                beendeOeffnung()
                springe(proxy)
                return
            case .neueste:
                startID = nil
                beendeOeffnung()
                springe(proxy)
                return
            case .weiterLaden:
                // The chat's own opening may still be paging; its result is the proof we are waiting for.
                if conversation.isLoadingOlder {
                    try? await Task.sleep(for: .milliseconds(100))
                    continue
                }
                guard seiten < 4 else {
                    // Kein Beweis in erreichbarer Tiefe: am neuesten öffnen, nie am obersten geladenen.
                    startID = nil
                    beendeOeffnung()
                    springe(proxy)
                    return
                }
                seiten += 1
                let vorher = stories.count
                await conversation.loadOlder()
                if stories.count == vorher, !conversation.reachedStart {
                    startID = nil
                    beendeOeffnung()
                    springe(proxy)
                    return
                }
            }
        }
        // The reader scrolled before the target was proved, or no proof came in reach: no jump beyond this point.
        #if DEBUG
        if ProcessInfo.processInfo.environment["MN_LABOR_STARTPOSITION"] != nil {
            print("labor.ende raum=\(conversation.roomID) grund=\(nutzerRollt ? "nutzer" : "frist") seiten=\(seiten)")
        }
        #endif
        startID = nil
        beendeOeffnung()
        if !nutzerRollt { springe(proxy) }
    }

    /// The target stands; the short opening window for repeated scrolls starts now, and the loaded stories count as
    /// seen. Marking seen after the decision must not move the target out from under the scroll.
    private func beendeOeffnung() {
        zielBekannt = true
        geoeffnet = Date()
        markiereGesehen()
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 18) {
                    ForEach(stories) { story in
                        StoryCard(story: story, conversation: conversation).id(story.id)
                    }
                    Color.clear.frame(height: 1).id("story-bottom")
                }
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .verlaufUnten()
            }
            .onScrollPhaseChange { _, phase in
                if nutzergeste(phase) { nutzerRollt = true }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
                // Pictures and videos arrive after the first scroll and grow the list; within the opening window the
                // target is taken again, afterwards the reader's position stands.
                springe(proxy)
            }
            // Opens and grows at its newest story; a short feed stands at the bottom by layout (`verlaufUnten`), never
            // through an alignment anchor.
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .onAppear {
                // Until the target is proved the feed stays at its newest story, never at the top of the loaded window.
                springe(proxy)
                if NSApp.isActive { Task { await conversation.markRead() } }
                Task { await entscheide(proxy) }
            }
            .onChange(of: stories.last?.id) {
                springe(proxy)
                if zielBekannt { markiereGesehen() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await conversation.markRead() }
                if zielBekannt { markiereGesehen() }
            }
        }
        .background(Theme.bgBase)
        .task {
            #if DEBUG
            if ProcessInfo.processInfo.environment["MN_DEBUG_MEDIA_CHECK"] == "1",
               let video = stories.first(where: { $0.kind.isVideo }) {
                _ = await conversation.thumbnail(for: video.id)
            }
            // Verifies download and file naming without playing the video.
            if ProcessInfo.processInfo.environment["MN_DEBUG_MEDIA_CHECK"] == "1" {
                let videos = stories.filter { $0.kind.isVideo }
                FileHandle.standardError.write(Data("MNMEDIA videos=\(videos.count)\n".utf8))
                if let video = videos.first {
                    if let file = await conversation.mediaFile(for: video, fileName: "video.mp4"),
                       let handle = try? FileHandle(forReadingFrom: file) {
                        let head = try? handle.read(upToCount: 12)
                        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
                        FileHandle.standardError.write(Data("MNMEDIA \(file.lastPathComponent) size=\(size ?? 0) head=\(head ?? Data())\n".utf8))
                    } else {
                        FileHandle.standardError.write(Data("MNMEDIA download failed\n".utf8))
                    }
                }
            }
            #endif
        }
    }
}

private struct StoryCard: View {
    let story: ChatMessage
    let conversation: ConversationModel
    @Environment(MedienAuswahl.self) private var medien: MedienAuswahl?

    private var fileName: String {
        switch story.kind {
        case .image(let n), .video(let n), .file(let n), .audio(let n): n
        default: ""
        }
    }
    private var isVideo: Bool { story.kind.isVideo }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RoomAvatar(roomID: conversation.roomID, name: story.senderName, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(story.senderName).font(.system(size: 13, weight: .semibold))
                    Text(story.timestamp.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
            }
            switch story.kind {
            case .image:
                Thumbnail(message: story, conversation: conversation, maxSize: 520)
            case .video:
                Button { medien?.oeffnen(story, in: conversation) } label: {
                    ZStack {
                        StoryThumbnail(messageID: story.id, conversation: conversation, message: story)
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 46))
                            .foregroundStyle(.white, Theme.cyan)
                            .shadow(radius: 6)
                        if let dauer = StatusDarstellung.dauer(story.videoDuration) {
                            Text(dauer)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Capsule().fill(.black.opacity(0.6)))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                                .padding(8)
                        }
                    }
                    .frame(maxWidth: 520)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.video")
            case .audio, .file:
                Label(fileName, systemImage: "doc").font(.system(size: 13)).foregroundStyle(Theme.cyan)
            default:
                EmptyView() // a text status: its body below is the story
            }
            if !story.body.isEmpty {
                // The text of a chat bubble: links open in the default browser and keep their colour (16.11.2026: a
                // shared link stood there as plain text; a selectable `Text` with its own modifiers drew it white in
                // build 1795).
                EntschluesselungsText(text: story.body, aktiv: false)
                    .font(.system(size: 14)).foregroundStyle(Theme.textPrimary).textSelection(.enabled)
                    .frame(maxWidth: 520, alignment: .leading)
                    .accessibilityIdentifier("story.text")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.bgSurface))
    }
}


/// Small video thumbnail with a play badge (used in stories and chat bubbles).
private struct StoryThumbnail: View {
    let messageID: String
    let conversation: ConversationModel
    /// Only a story passes the message: it may draw a still from the film when the event carries no thumbnail.
    /// Chat rows leave it nil and keep their placeholder instead of downloading the whole video.
    var message: ChatMessage?
    var height: CGFloat = 240
    @State private var image: NSImage?
    @State private var fehler = false
    @State private var neuversuch = MedienNeuversuch()

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(maxWidth: 520, maxHeight: height)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                MedienPlatzhalter(art: .video, lage: fehler ? .fehler : .laedt,
                                  groesse: CGSize(width: 320, height: height),
                                  aufErneutLaden: fehler ? { erneutLaden() } : nil)
            }
        }
        .frame(maxWidth: 520, minHeight: height)
        .task(id: "\(messageID)-\(conversation.medienStand(fuer: messageID))-\(neuversuch.kennung)") { await lade() }
    }

    /// A failed still can be tried again; the task is keyed on the attempt.
    private func erneutLaden() {
        fehler = false
        neuversuch.erneut()
    }

    private func lade() async {
        if let data = await conversation.thumbnail(for: messageID), let bild = NSImage(data: data) {
            image = bild
            return
        }
        guard let message, case .video = message.kind else {
            fehler = true
            return
        }
        if let data = await conversation.videoFrame(for: message), let bild = NSImage(data: data) {
            image = bild
        } else {
            fehler = true
        }
    }
}

/// AVPlayerView host (AVKit's SwiftUI VideoPlayer crashes on macOS 27 in this build).
struct CameraPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

/// The composer's small tile: one surface, one stroke and a visible hover/pressed state, shared by the attachment
/// button and the buttons beside it, so no composer button looks broken.
private struct ComposerKnopfStil: ButtonStyle {
    var ecke: CGFloat = 12
    var rahmen: Color = Theme.line
    /// A 44 pt target; microphone, camera and attachment all use this one tile.
    var groesse: CGFloat = 44

    func makeBody(configuration: Configuration) -> some View {
        Koerper(configuration: configuration, ecke: ecke, rahmen: rahmen, groesse: groesse)
    }

    private struct Koerper: View {
        let configuration: ButtonStyleConfiguration
        let ecke: CGFloat
        let rahmen: Color
        let groesse: CGFloat
        @State private var hovered = false

        var body: some View {
            configuration.label
                .frame(width: groesse, height: groesse)
                .background(RoundedRectangle(cornerRadius: ecke).fill(hovered ? Theme.hover : Theme.bgElevated))
                .overlay(RoundedRectangle(cornerRadius: ecke)
                    .stroke(configuration.isPressed ? Theme.cyan : rahmen))
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
        }
    }
}
