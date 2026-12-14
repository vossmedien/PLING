import MNCore
import MNMatrix
import MNSummary
import SwiftUI
import UIKit

/// Thin coordinator for an open iPhone chat: composes the isolated header (`PhoneChatHeaderModifier`), timeline
/// (`PhoneTimelineView`) and composer (`PhoneComposerView`) so typing never re-evaluates the timeline and unrelated
/// `inbox.rooms` updates only refresh the header chrome.
struct PhoneConversationView: View {
    /// Horizontal inset of the chat's rows. An own bubble may move this far right before its trailing edge reaches
    /// the screen's edge; the reply arrow then stands at the bubble instead of the row (`AntwortWischModifier`).
    static let zeilenEinzug: CGFloat = 12

    @Environment(InboxModel.self) private var inbox
    @Environment(\.scenePhase) private var phase
    @GlitchFensterAktiv private var fensterAktiv
    let roomID: String
    /// The message a notification or the assistant's jump leads to.
    var focusEventID: String?
    /// The assistant's jump sends no receipt.
    var silentOpen = false

    /// Ends with the way to the newest messages, the chat must not jump back there.
    @State private var fokusOffen = true
    @State private var chatFehlt = false
    /// Text, draft, dictation and edit mode of the composer live in the shared field type (MNMatrix), the same one
    /// the Mac composer uses: a sent message never comes back into field or draft. Never read in this `body`.
    @State private var eingabe = Eingabefeld()
    @State private var fokusWunsch = 0
    @State private var bruecke = PhoneChatBruecke()
    /// Bubble sizes (from `CGSize` geometry change) and weak `UIView` anchors for on-demand global overlay rects.
    @State private var blasenAnker = BlasenAnkerSpeicher()

    @State private var showSearch = false
    @State private var query = ""
    @State private var scrollTarget: String?
    @State private var showGallery = false
    @State private var showProfile = false
    @State private var showSummary = false
    @State private var chatOverview: ChatOverview?
    @State private var summaryBasis = ""
    @State private var summarizing = false
    /// The message whose „Weiterleiten“ picker is open, with the chat it was picked in.
    @State private var weiterleitung: PhoneWeiterleitung?
    @State private var appHinweis: String?
    /// The message whose long-press overlay is open; only one at a time.
    @State private var overlayZiel: NachrichtOverlayZiel?
    /// What an overlay action opens after the overlay closed (sheet, alert, keyboard).
    @State private var nachOverlay: (() -> Void)?
    /// The message whose full emoji selection is open.
    @State private var alleReaktionenFuer: ChatMessage?
    /// The own message whose reader list is open.
    @State private var infoFuer: ChatMessage?
    /// The message waiting for the delete confirmation.
    @State private var loeschKandidat: ChatMessage?
    /// Shown when the service's own delete window has passed; no redaction is sent then.
    @State private var loeschGrenze: String?

    var body: some View {
        VStack(spacing: 0) {
            GlitchKopfband(freiLinks: 140, samen: 405, teile: 22, alsStreifen: true)
            if let conversation = inbox.conversation, conversation.roomID == roomID {
                if conversation.summary?.isStatusFeed == true {
                    PhoneStoryFeed(conversation: conversation)
                } else {
                    if conversation.summary?.isImported == true {
                        Text("Importierter Verlauf – Uhrzeiten können vom Original abweichen.")
                            .font(.caption2).foregroundStyle(Theme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(Theme.bgSurface)
                    }
                    if showSearch {
                        PhoneChatSearchBar(conversation: conversation, query: $query,
                                           showSearch: $showSearch, scrollTarget: $scrollTarget)
                    }
                    if let appHinweis {
                        OriginalAppHinweisLeiste(text: appHinweis) { self.appHinweis = nil }
                    }
                    PhoneTimelineView(conversation: conversation,
                                      createdHere: inbox.isCreatedRoom(conversation.roomID),
                                      focusEventID: focusEventID,
                                      blasenAnker: blasenAnker,
                                      bruecke: bruecke,
                                      fokusOffen: $fokusOffen,
                                      scrollTarget: $scrollTarget,
                                      reaktionsregel: reaktionsregel,
                                      onAntworte: antworte,
                                      onOeffneOverlay: oeffneOverlay,
                                      onReagiere: reagiere,
                                      onZuNeuesten: { inbox.selectRoom(id: roomID) },
                                      onInfoFuer: { infoFuer = $0 })
                    if let notice = conversation.summary?.removalNotice {
                        HStack(spacing: 6) {
                            Image(systemName: "person.crop.circle.badge.minus")
                            Text(notice).font(.caption2)
                            Spacer(minLength: 4)
                            if conversation.summary?.successorRoomID != nil {
                                Button("Zum neuen Raum") { inbox.openSuccessor(of: conversation.roomID) }
                                    .font(.caption2.bold())
                                    .accessibilityIdentifier("chat.nachfolger")
                            }
                        }
                        .foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(Theme.bgSurface)
                        .accessibilityIdentifier("chat.entfernt")
                    } else {
                        PhoneComposerView(roomID: roomID, conversation: conversation, eingabe: eingabe,
                                          bruecke: bruecke, fokusWunsch: fokusWunsch,
                                          istVerdeckt: { showGallery }, raeumeWeg: { showGallery = false })
                    }
                }
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    if chatFehlt {
                        Text("Der Chat lädt noch oder ist nicht mehr da.").font(.footnote).foregroundStyle(Theme.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task {
                    try? await Task.sleep(for: .seconds(10))
                    if !Task.isCancelled { chatFehlt = true }
                }
            }
        }
        .background(Theme.bgBase)
        .themeNavigationKopf()
        .modifier(PhoneChatHeaderModifier(roomID: roomID, appHinweis: $appHinweis,
                                          onSummarize: startSummary,
                                          onSearch: { showSearch.toggle(); query = "" },
                                          onGallery: { showGallery = true },
                                          onProfile: { showProfile = true }))
        .onDisappear { Sprachwiedergabe.shared.beenden() }
        .onChange(of: phase) { _, neu in
            // A voice note ends cleanly when the app leaves the active state; coming back does not resume it.
            if Sprachwiedergabe.endetImHintergrund(phaseAktiv: neu == .active) { Sprachwiedergabe.shared.beenden() }
        }
        .phoneMedienScrollWache()
        .phoneMedienBuehne(inbox.conversation)
        .sheet(isPresented: $showGallery, onDismiss: { BildKopieUebergabe.shared.praesentationZu() }) {
            if let conversation = inbox.conversation { PhoneGallery(conversation: conversation) }
        }
        .fullScreenCover(item: $overlayZiel, onDismiss: {
            let danach = nachOverlay
            nachOverlay = nil
            danach?()
        }) { ziel in
            PhoneNachrichtOverlay(ziel: ziel, regel: reaktionsregel(fuer: ziel.message),
                                  aktionen: overlayAktionen(fuer: ziel.message),
                                  hinweis: overlayHinweis(ziel.message),
                                  namen: { inbox.conversation?.reaktionsNamen($0) ?? [] },
                                  onReaktion: { reagiere($0, auf: ziel.message) },
                                  onAlle: { schliesseOverlay { alleReaktionenFuer = ziel.message } },
                                  onAktion: { fuehreAus($0, an: ziel.message) },
                                  onSchliessen: { schliesseOverlay() }) {
                if let conversation = inbox.conversation {
                    PhoneNachrichtBlase(message: ziel.message, gruppe: ziel.gruppe, conversation: conversation)
                }
            }
            .presentationBackground(.clear)
        }
        .sheet(item: $alleReaktionenFuer) { message in
            ReaktionsAuswahl(regel: reaktionsregel(fuer: message),
                             onWaehle: { emoji in
                                 reagiere(emoji, auf: message)
                                 alleReaktionenFuer = nil
                             },
                             onSchliessen: { alleReaktionenFuer = nil })
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $infoFuer) { message in
            if let conversation = inbox.conversation, conversation.roomID == roomID {
                LeseInfoAnsicht(message: message, conversation: conversation)
                    .presentationDetents([.medium, .large])
            }
        }
        .sheet(item: $weiterleitung) { auswahl in
            PhoneForwardPicker(message: auswahl.message, conversation: auswahl.conversation)
        }
        .alert(loeschKandidat?.isOwn == true ? "Für alle löschen?" : "Nachricht löschen?",
               isPresented: Binding(get: { loeschKandidat != nil },
                                    set: { if !$0 { loeschKandidat = nil } })) {
            Button("Abbrechen", role: .cancel) { loeschKandidat = nil }
            Button("Löschen", role: .destructive) {
                if let message = loeschKandidat {
                    Task { await inbox.conversation?.loesche(message) }
                }
                loeschKandidat = nil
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
        .sheet(isPresented: $showProfile) { PhoneProfileSheet(roomID: roomID) }
        .sheet(isPresented: $showSummary) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if summarizing {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(AppText.loading(summaryLanguage)).foregroundStyle(Theme.textSecondary)
                            }
                        } else if let chatOverview {
                            ChatOverviewContent(overview: chatOverview)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                }
                .background(Theme.bgBase)
                .navigationTitle(AppText.overview(summaryLanguage))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(AppText.done(summaryLanguage)) { showSummary = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .onAppear {
            #if DEBUG
            if PhoneSummaryLab.isEnabled {
                Task {
                    try? await Task.sleep(for: .milliseconds(1200))
                    startSummary()
                }
            }
            #endif
            GlitchSystem.shared.chatGewechselt(fensterLebendig: fensterAktiv)
            chatOeffnen()
            // An edit left open in an earlier visit must not take the draft as its new text.
            inbox.conversation?.bearbeitenAbbrechen()
            // The field takes the saved draft; text typed before this ran stays and becomes the draft (Eingabefeld).
            eingabe.oeffne(entwurf: inbox.draft(for: roomID)) { inbox.saveDraft($0, for: roomID) }
            #if DEBUG
            if let draft = ProcessInfo.processInfo.environment["MN_DEBUG_DRAFT"] {
                eingabe.text = draft
            }
            if let body = ProcessInfo.processInfo.environment["MN_DEBUG_REPLY"] {
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    guard let conversation = inbox.conversation,
                          let message = conversation.rows.compactMap({ row -> ChatMessage? in
                              if case .message(let m) = row, m.body.contains(body) { return m }
                              return nil
                          }).last else { return }
                    conversation.replyingTo = message
                }
            }
            if let term = ProcessInfo.processInfo.environment["MN_DEBUG_SEARCH"] {
                query = term
                showSearch = true
            }
            if ProcessInfo.processInfo.environment["MN_DEBUG_GALLERY"] == "1" {
                showGallery = true
            }
            if let body = ProcessInfo.processInfo.environment["MN_DEBUG_BOOKMARK"] {
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    guard let conversation = inbox.conversation,
                          let message = conversation.rows.compactMap({ row -> ChatMessage? in
                              if case .message(let m) = row, m.body.contains(body) { return m }
                              return nil
                          }).first else { return }
                    inbox.toggleBookmark(message, roomID: conversation.roomID,
                                         roomName: inbox.roomName(for: conversation.roomID))
                }
            }
            #endif
        }
    }

    /// Service and bridge limits for one message's reaction bar.
    private func reaktionsregel(fuer message: ChatMessage) -> Reaktionsregel {
        let netz = inbox.conversation?.summary?.network ?? inbox.rooms.first { $0.id == roomID }?.network ?? .matrix
        return Reaktionsregel.regel(network: netz, bridge: inbox.chatActionFacts(roomID)?.bridge)
    }

    /// The overlay menu of one message: only what works for it (`Nachrichtenaktion.verfuegbar`), worded for its case.
    private func overlayAktionen(fuer message: ChatMessage) -> [OverlayAktion] {
        let kannLoeschen = inbox.conversation?.kannLoeschen(message) ?? false
        let kannBearbeiten = inbox.conversation?.kannBearbeiten(message) ?? false
        return Nachrichtenaktion.verfuegbar(fuer: message, kannLoeschen: kannLoeschen,
                                            kannBearbeiten: kannBearbeiten).map { art in
            let titel: String = switch art {
            case .loeschen: message.isOwn ? "Für alle löschen" : "Nachricht löschen"
            case .merken: inbox.isBookmarked(message.eventID) ? "Lesezeichen entfernen" : "Merken"
            default: art.titel
            }
            return OverlayAktion(art: art, titel: titel)
        }
    }

    /// Every action closes the overlay first; sheets and alerts follow once it is gone, so they never meet it.
    private func fuehreAus(_ art: Nachrichtenaktion, an message: ChatMessage) {
        switch art {
        case .antworten:
            schliesseOverlay { antworte(auf: message) }
        case .bearbeiten:
            schliesseOverlay {
                inbox.conversation?.beginneBearbeiten(message)
                fokusWunsch += 1
            }
        case .kopieren:
            UIPasteboard.general.string = message.body
            schliesseOverlay()
        case .weiterleiten:
            // The chat is held at the tap: a chat switch while the picker is open must not change the source.
            guard let conversation = inbox.conversation else { return schliesseOverlay() }
            schliesseOverlay { weiterleitung = PhoneWeiterleitung(message: message, conversation: conversation) }
        case .merken:
            schliesseOverlay()
            guard let conversation = inbox.conversation else { return }
            inbox.toggleBookmark(message, roomID: conversation.roomID, roomName: inbox.roomName(for: conversation.roomID))
        case .info:
            // Who read it is a question about one's own message; the sheet shows readers and the rest of the group.
            schliesseOverlay { infoFuer = message }
        case .loeschen:
            schliesseOverlay {
                guard let conversation = inbox.conversation else { return }
                if case .abgelaufen(let text) = conversation.redaktionsZustand(fuer: message) {
                    loeschGrenze = text
                } else {
                    loeschKandidat = message
                }
            }
        }
    }

    /// Reply from the swipe, the overlay or VoiceOver: the quote stands above the field and the keyboard comes up.
    private func antworte(auf message: ChatMessage) {
        guard message.eventID != nil else { return }
        inbox.conversation?.replyingTo = message
        fokusWunsch += 1
    }

    /// Opens the overlay at the bubble's live window frame (queried on demand via `BlasenAnker`). Its own presentation
    /// runs without the system slide; the overlay fades in by itself (or not at all under Reduce Motion).
    private func oeffneOverlay(_ message: ChatMessage, gruppe: Nachrichtengruppe) {
        guard let rahmen = blasenAnker.globalRahmen(fuer: message.id) else { return }
        var ohneAnimation = Transaction()
        ohneAnimation.disablesAnimations = true
        withTransaction(ohneAnimation) {
            overlayZiel = NachrichtOverlayZiel(message: message, gruppe: gruppe, rahmen: rahmen)
        }
    }

    /// `danach` runs once the overlay is really gone (the cover's dismiss), so a sheet or alert can present.
    private func schliesseOverlay(danach: (() -> Void)? = nil) {
        nachOverlay = danach
        var ohneAnimation = Transaction()
        ohneAnimation.disablesAnimations = true
        withTransaction(ohneAnimation) { overlayZiel = nil }
    }

    /// The one limit worth naming above the menu: the reaction rule, or that a reply only goes out as a quote.
    private func overlayHinweis(_ message: ChatMessage) -> String? {
        guard let conversation = inbox.conversation else { return nil }
        let regel = reaktionsregel(fuer: message)
        let teile = [regel.verfuegbar ? regel.hinweis : nil, conversation.antworthinweis].compactMap { $0 }
        return teile.isEmpty ? nil : teile.joined(separator: " ")
    }

    private var loeschBestaetigung: String {
        guard let message = loeschKandidat else { return "" }
        let netz = inbox.conversation?.summary?.network ?? inbox.rooms.first { $0.id == roomID }?.network ?? .matrix
        return Loeschtexte.bestaetigung(netz: netz, eigen: message.isOwn)
    }

    private func reagiere(_ emoji: String, auf message: ChatMessage) {
        schliesseOverlay()
        let eigene = message.reactions.filter(\.mine).map(\.key)
        Task {
            await inbox.conversation?.toggleReaction(Reaktionen.schluessel(fuer: emoji, eigene: eigene), on: message)
        }
    }

    /// The chat language drives the chrome exactly like the section titles.
    private var summaryLanguage: SummaryLanguage {
        chatOverview?.language ?? inbox.conversation?.overviewLanguage ?? .german
    }

    /// Starts the one shared overview for this chat. The basis keeps a cached result from showing after
    /// new messages arrived; the next tap recomputes instead.
    private func startSummary() {
        showSummary = true
        guard !summarizing else { return }
        #if DEBUG
        if let lab = PhoneSummaryLab.isEnabled ? PhoneSummaryLab.labChat : nil {
            summarizing = true
            Task {
                chatOverview = await Task.detached(priority: .userInitiated) {
                    ChatOverviewService().overview(of: lab)
                }.value
                summarizing = false
            }
            return
        }
        #endif
        guard let conversation = inbox.conversation else { return }
        summarizing = true
        Task {
            // Snapshot on the main actor, fingerprint and overview off it.
            let request = await ChatSummaryRequest.make(conversation: conversation, roomID: roomID)
            if let request, chatOverview == nil || summaryBasis != request.basis {
                chatOverview = request.overview
                summaryBasis = request.basis
            }
            summarizing = false
        }
    }

    /// Back at a chat that already shows the message of its notification nothing has to reload.
    private func chatOeffnen() {
        #if DEBUG
        if PhoneSummaryLab.isEnabled { return }
        #endif
        let fokus = fokusOffen ? focusEventID : nil
        if fokus != nil, inbox.conversation?.roomID == roomID, inbox.conversation?.focusEventID == fokus { return }
        inbox.selectRoom(id: roomID, focusEventID: fokus, silentOpen: silentOpen,
                         fromNotification: fokus != nil && !silentOpen)
    }
}
