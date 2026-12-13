import AVFoundation
import AVKit
import PhotosUI
import UniformTypeIdentifiers
import QuickLook
import MNCockpit
import MNCore
import MNMatrix
import MNGif
import MNSummary
import SwiftUI
import UIKit

/// A chat on the navigation path. `focusEventID` is the message a notification leads to, `anlass` tells a second tap
/// on the same notification from the first, which would otherwise find the path unchanged.
private struct ChatZiel: Hashable {
    var roomID: String
    var focusEventID: String?
    /// The assistant's jump never sends a read receipt (N15).
    var silentOpen = false
    var anlass: UUID?
}

struct PhoneInboxView: View {
    @Environment(InboxModel.self) private var inbox
    @Environment(CockpitModel.self) private var cockpit: CockpitModel?
    @State private var path: [ChatZiel] = []
    @State private var showBookmarks = false
    @State private var showSettings = false
    @State private var showNewMessage = false
    @State private var neuAnmelden = false
    @State private var abmelden = false
    @State private var suchfeldAktiv = false
    @State private var reihenfolge = InboxRowOrder()
    /// True while the list is away from its top; the row order then holds instead of sorting under the eyes.
    @State private var abseitsVomAnfang = false
    @State private var einklappen = LeistenEinklappen()
    @Environment(\.scenePhase) private var phase
    @State private var reactionHinweise = ReaktionshinweisAnzeige()
    /// Das Logo in der Toolbar öffnet Plingy über dem Postfach.
    @State private var zeigtPlingy = false
    /// The chat whose label sheet is open (swipe or long press → "Labels").
    @State private var labelBlattRaum: String?

    private var messageHits: [SearchHit] { inbox.search.count >= 2 ? inbox.visibleMessageHits : [] }

    /// Der gewählte Dienst oder die gewählte Anmeldung als Titel; sonst „Posteingang“.
    private var titel: String {
        if inbox.imOnly { return "Nachrichten" }
        let gewaehlt = inbox.filterableServiceEntries.filter { inbox.isServiceFiltered($0) }
        guard gewaehlt.count == 1, let entry = gewaehlt.first else { return "Posteingang" }
        return entry.loginID == nil ? entry.network.displayName : inbox.displayName(for: entry)
    }

    var body: some View {
        @Bindable var inbox = inbox
        NavigationStack(path: $path) {
            List {
                // Marks the top of the list for the two rows and the held row order, on every system: it is on screen
                // only while the list stands at its top.

                if inbox.needsSignIn {
                    PhoneHinweis(text: inbox.signInReason ?? "Deine Anmeldung ist abgelaufen. Melde dich neu an.", symbol: "person.crop.circle.badge.exclamationmark",
                                 aktion: "Neu anmelden") { neuAnmelden = true }
                        .confirmationDialog("Neu anmelden?", isPresented: $neuAnmelden, titleVisibility: .visible) {
                            Button("Neu anmelden", role: .destructive) { Task { await inbox.logout() } }
                            Button("Abbrechen", role: .cancel) {}
                        } message: {
                            Text("Entwürfe, Lesezeichen und geplante Nachrichten auf diesem Gerät gehen dabei verloren.")
                        }
                }
                if let error = inbox.errorMessage {
                    PhoneHinweis(text: error, symbol: "exclamationmark.triangle", aktion: "OK") { inbox.errorMessage = nil }
                }
                if let warnung = inbox.duplicateKeyWarning, !inbox.needsSignIn {
                    PhoneHinweis(text: warnung, symbol: "exclamationmark.triangle.fill", aktion: "Schließen") { inbox.duplicateKeyWarning = nil }
                        .accessibilityIdentifier("inbox.schluesselWarnung")
                }
                if inbox.isEverythingSilenced() {
                    StummHinweis(inbox: inbox)
                        .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                        .listRowBackground(Color.clear)
                }

                if !messageHits.isEmpty {
                    Section("Nachrichten") {
                        ForEach(messageHits) { hit in
                            NavigationLink(value: ChatZiel(roomID: hit.roomID)) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(inbox.roomName(for: hit.roomID)).font(.subheadline.bold())
                                    Text(hit.body).font(.footnote).foregroundStyle(Theme.textSecondary).lineLimit(2)
                                }
                            }
                        }
                    }
                }
                // Only the open chat keeps its place in "Neu"; every other row sorts normally, also while it is open.
                // `listedRooms` is the shared rule: a search also draws rooms without a loaded message.
                let geordnet = reihenfolge.arranged(inbox.listedRooms,
                                                    id: \.id, held: abseitsVomAnfang,
                                                    context: inbox.listContext, bucket: {
                    Self.bucket($0, zeigtNeu: inbox.preferences.unreadSection, searching: inbox.isSearching)
                }, pinned: inbox.conversation?.roomID, activity: \.timestamp)
                let neue = geordnet.filter { $0.bucket == 0 }.map(\.row)
                let statusRooms = geordnet.filter { $0.bucket == 1 && $0.row.isStatusFeed }.map(\.row)
                let chatRooms = geordnet.filter { $0.bucket == 1 && !$0.row.isStatusFeed }.map(\.row)
                let verlauf = geordnet.filter { $0.bucket == 3 }.map(\.row)
                // Fixed order, same as on the Mac: the cockpit, stories, then "Neu", then the rest.
                if let cockpit, cockpit.isConfigured, !cockpit.conversations.isEmpty {
                    Section {
                        ForEach(cockpit.conversations) { conversation in
                            NavigationLink {
                                CockpitChatAnsicht(
                                    model: cockpit, conversation: conversation.conversationID,
                                    transcribe: { url in
                                        try await OnDeviceTranscribe.textLocally(fileURL: url)
                                    })
                            } label: {
                                CockpitReihe(model: cockpit, conversation: conversation, isSelected: false)
                            }
                            .accessibilityIdentifier("cockpit.\(conversation.kind.rawValue)")
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Text("Cockpit").textCase(nil).font(.footnote.weight(.semibold))
                            Spacer()
                            // The connection state stands in the chat's header; here only a problem shows.
                            if cockpit.statusLine != nil { CockpitStatusZeile(model: cockpit) }
                        }
                    }
                }
                // Fixed order, same as on the Mac: stories, then "Neu", then the normal list. The assistant is
                // no longer a row; the button beside the search is the way in (N15, 2.11.2026).
                if !statusRooms.isEmpty {
                    Section {
                        ForEach(statusRooms) { room in
                            NavigationLink(value: ChatZiel(roomID: room.id)) { PhoneStatusRow(room: room) }
                                .listRowBackground(GlitchZeilenHintergrund(id: room.id, fuellung: Theme.cyan.opacity(0.08)))
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Text(StatusDarstellung.kopf(unseen: inbox.statusUnseenTotal))
                                .textCase(nil).font(.footnote.weight(.semibold))
                            Spacer()
                        }
                    }
                }
                if !neue.isEmpty {
                    Section {
                        if !inbox.preferences.unreadSectionCollapsed {
                            ForEach(neue) { chatZeile($0, inNew: true) }
                        }
                    } header: {
                        PhoneNeuKopf(anzahl: neue.count, eingeklappt: inbox.preferences.unreadSectionCollapsed) {
                            inbox.preferences.unreadSectionCollapsed.toggle()
                        }
                    }
                }
                if neue.isEmpty {
                    Section {
                        ForEach(chatRooms) { chatZeile($0) }
                    }
                } else {
                    Section {
                        ForEach(chatRooms) { chatZeile($0) }
                    } header: {
                        Text(restTitel).textCase(nil).font(.footnote.weight(.semibold))
                    }
                }
                if !verlauf.isEmpty {
                    Section("Verlauf") {
                        ForEach(verlauf) { chatZeile($0) }
                    }
                }
            }
            // Fixed above the list, not a row: the band, then the service and filter rows. Both rows fold away
            // while the list is read downwards, so the list keeps the space. The calm look gives the band no height.
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    GlitchKopfband(freiLinks: 140, samen: 405, teile: 22, alsStreifen: true)
                    if !einklappen.eingeklappt {
                        DienstLeiste(inbox: inbox)
                        FilterChipLeiste(inbox: inbox, groesse: 13)
                        Rectangle().fill(Theme.line).frame(height: 1).padding(.horizontal, 16)
                    }
                }
                .background(Theme.bgBase)
                .animation(.easeOut(duration: 0.18), value: einklappen.eingeklappt)
            }
            // Bound to the list itself, not to a row: the observer keeps reporting when a row scrolls away, so
            // scrolling up works at any depth.
            .listenLage(einklappen, abseits: $abseitsVomAnfang)
            // An empty result has no scroll left to report: its filter row must never stay folded with no way back.
            .onChange(of: inbox.visibleRooms.isEmpty) { _, leer in
                if leer { einklappen.aufklappen() }
            }
            // Back on the list: the chat is no longer open, so its "Neu" hold ends. Covers the back button,
            // the interactive swipe and a notification jump that was popped.
            .onChange(of: path) { _, neu in
                if neu.isEmpty, inbox.conversation != nil { inbox.selectRoom(id: nil) }
            }
            // The user leaves the list (app goes away): the just-read row goes like any other read chat. Pushing a
            // chat must NOT release it; coming back to the list is exactly when the row has to still be there.
            .onChange(of: phase) { _, neu in
                if neu == .background {
                    inbox.releaseHeldRoom()
                    // A stale open chat left over after a pop must not keep its Neu bucket either.
                    if path.isEmpty, inbox.conversation != nil { inbox.selectRoom(id: nil) }
                }
            }
            .listStyle(.plain)
            .glitchScrollwaechter()
            .scrollContentBackground(.hidden)
            .background(Theme.bgBase)
            .glassNavigation()
            .themeNavigationKopf()
            .searchable(text: $inbox.search, isPresented: $suchfeldAktiv, prompt: "Suchen")
            .glitchEingabefeld(fokus: suchfeldAktiv, text: inbox.search)
            .task(id: inbox.search) { await inbox.searchMessages() }
            .sheet(isPresented: $showBookmarks) { PhoneBookmarksView() }
            .sheet(isPresented: $showSettings) { PhoneSettingsView() }
            .sheet(isPresented: Binding(get: { labelBlattRaum != nil }, set: { if !$0 { labelBlattRaum = nil } })) {
                if let roomID = labelBlattRaum { PhoneLabelBlatt(preferences: inbox.preferences, roomID: roomID) }
            }
            .fullScreenCover(isPresented: $zeigtPlingy) { PlingySpielView(onBestwert: { inbox.plingyBestwertMelden() }) }
            .sheet(isPresented: $showNewMessage) {
                PhoneNewMessageSheet { roomID in
                    if !path.isEmpty { path.removeAll() }
                    path.append(ChatZiel(roomID: roomID))
                }
            }
            .task {
                // What `open()` of a conversation asks before it sends a read receipt.
                // A selected room alone proves nothing: a bookmark selects it and stays on this list.
                inbox.isRoomVisible = { roomID in
                    UIApplication.shared.applicationState == .active && path.last?.roomID == roomID
                }
                #if DEBUG
                if ProcessInfo.processInfo.environment["MN_DEBUG_BOOKMARKS"] == "1" { showBookmarks = true }
                if ProcessInfo.processInfo.environment["MN_DEBUG_NEWMESSAGE"] == "1" { showNewMessage = true }
                if ProcessInfo.processInfo.environment["MN_DEBUG_SETTINGS"] == "1" { showSettings = true }
                if ProcessInfo.processInfo.environment["MN_DEBUG_SUCHE"] == "1" { suchfeldAktiv = true }
                if let filter = ProcessInfo.processInfo.environment["MN_DEBUG_FILTER"].flatMap(InboxFilter.init(rawValue:)) {
                    inbox.filter = InboxFilterSelection([filter])
                }
                if let network = ProcessInfo.processInfo.environment["MN_DEBUG_NETWORK"].flatMap(Network.init(rawValue:)) { inbox.networkFilter = [network] }
                #endif
            }
            .navigationTitle(titel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 6) {
                        PlingyLogoKnopf(breite: 44, pling: PlingSignal.shared.zaehler) { zeigtPlingy = true }
                        // The whole app with one tap, the same four durations as the settings page.
                        Menu {
                            stummMenue(inbox: inbox, dienst: nil)
                        } label: {
                            Image(systemName: inbox.isEverythingSilenced() ? "bell.slash.fill" : "bell")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(inbox.isEverythingSilenced() ? Theme.cyan : Theme.textSecondary)
                                .frame(width: 30, height: 30)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(inbox.isEverythingSilenced() ? "Mitteilungen sind stumm" : "Alle Mitteilungen stummschalten")
                        .accessibilityIdentifier("inbox.stumm")
                    }
                }
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 5) {
                        GlitchTitel(titel).font(.system(size: 20, weight: .bold, design: .monospaced))
                        // A quiet dot for unseen stories, the same job as the Mac rail's mark.
                        if inbox.statusUnseenTotal > 0 {
                            Circle().fill(Theme.cyan).frame(width: 7, height: 7)
                                .accessibilityLabel("neue Storys")
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showNewMessage = true } label: { Image(systemName: "square.and.pencil") }
                        .accessibilityLabel("Neue Nachricht")
                        .accessibilityIdentifier("inbox.newMessage")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Profil", selection: Binding(get: { inbox.preferences.activeProfileID ?? "" },
                                                            set: { inbox.preferences.activeProfileID = $0.isEmpty ? nil : $0 })) {
                            Text("Alle Dienste").tag("")
                            ForEach(inbox.preferences.profiles) { Text($0.name).tag($0.id) }
                        }
                        Button("Einstellungen") { showSettings = true }
                        // The phone navigates by its path, not by the selection the Mac reads: push the room.
                        Button("Notizen an mich") {
                            Task {
                                guard let roomID = await inbox.notizRaum() else { return }
                                path = [ChatZiel(roomID: roomID, anlass: UUID())]
                            }
                        }
                        Button("Gespeicherte Nachrichten") { showBookmarks = true }
                        Button("Alle als gelesen") { Task { await inbox.markAllRead() } }
                        Button("Abmelden", role: .destructive) { abmelden = true }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityIdentifier("inbox.menu")
                }
                // iOS 26: the search lives in the bottom bar. The assistant sits to its right in the same bar. While
                // the search or the keyboard is open the button steps aside, so it can cover neither

                if #available(iOS 26.0, *) {
                    DefaultToolbarItem(kind: .search, placement: .bottomBar)
                    if !suchfeldAktiv {
                        ToolbarItem(placement: .bottomBar) {
                            AssistantButton(hasUnread: AssistantController.shared.hasUnreadAnswer) {
                                oeffneAssistent()
                            }
                        }
                    }
                } else if !suchfeldAktiv {
                    // iOS 18 has no bottom search: the top bar next to the search is the corresponding place.
                    ToolbarItem(placement: .topBarTrailing) {
                        AssistantButton(hasUnread: AssistantController.shared.hasUnreadAnswer) {
                            oeffneAssistent()
                        }
                    }
                }
            }
            // On the list: a dialog hanging on the menu would go away with it.
            .confirmationDialog("Abmelden?", isPresented: $abmelden, titleVisibility: .visible) {
                Button("Abmelden", role: .destructive) { Task { await inbox.logout() } }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text("Entwürfe, Lesezeichen und geplante Nachrichten auf diesem Gerät gehen dabei verloren.")
            }
            .navigationDestination(for: ChatZiel.self) { ziel in
                if ziel.roomID == AssistantController.route {
                    AssistantChatView(controller: AssistantController.shared).glassNavigation()
                } else {
                    PhoneConversationView(roomID: ziel.roomID, focusEventID: ziel.focusEventID,
                                          silentOpen: ziel.silentOpen).id(ziel).glassNavigation()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .assistantJump)) { note in
                guard let target = note.object as? [String: String],
                      let roomID = target["roomID"] else { return }
                path = [ChatZiel(roomID: roomID, focusEventID: target["eventID"], silentOpen: true, anlass: UUID())]
            }
            .task(id: inbox.rooms.count) {
                #if DEBUG
                guard path.isEmpty, let target = ProcessInfo.processInfo.environment["MN_DEBUG_ROOM"] else { return }
                // An exact name first: "Erfundene Gruppe" must not open "Erfundene Gruppe gelesen".
                if let room = inbox.visibleRooms.first(where: { $0.name == target })
                    ?? inbox.visibleRooms.first(where: { $0.name.localizedCaseInsensitiveContains(target) }) {
                    // `MN_DEBUG_FOKUS_EREIGNIS` opens it the way a notification does, at that invented event.
                    path.append(ChatZiel(roomID: room.id,
                                         focusEventID: ProcessInfo.processInfo.environment["MN_DEBUG_FOKUS_EREIGNIS"]))
                }
                #endif
            }
            .overlay {
                if inbox.visibleRooms.isEmpty {
                    if inbox.rooms.isEmpty {
                        PlingLeerzustand(hinweis: "Verbinde Dienste in Pling auf dem Mac.")
                    } else if messageHits.isEmpty {
                        FilterLeerzustand(inbox: inbox)
                            .background(Theme.bgBase)
                    }
                }
            }
            #if DEBUG
            // Lab only: the app icon's count, so a test can read it. Never shown without the environment switch.
            .overlay(alignment: .topTrailing) {
                if ProcessInfo.processInfo.environment["MN_DEBUG_BADGE"] == "1" {
                    Text("\(inbox.badgeCount)")
                        .font(.caption2.monospaced()).foregroundStyle(.white)
                        .padding(4).background(.black.opacity(0.75))
                        .padding(.top, 50).padding(.trailing, 12)
                        .accessibilityIdentifier("inbox.badge")
                }
            }
            #endif
            // One pling per incoming message, throttled to one per 3 s by `PlingSignal`.
            .onChange(of: inbox.totalUnread) { alt, neu in
                if neu > alt { PlingSignal.shared.neueNachricht() }
            }
        }
        // On the stack, not the list: the list stops listening once a chat covers it. `initial`, because at a cold
        // start the tap comes before this view exists.
        .onChange(of: inbox.notificationOpening, initial: true) {
            guard let ziel = inbox.takeNotificationOpening() else { return }
            showBookmarks = false
            showSettings = false
            path = [ChatZiel(roomID: ziel.roomID, focusEventID: ziel.eventID, anlass: UUID())]
        }
        // On the stack as well: a confirmation opened from a row or the chat toolbar must outlive both.
        .chatAktionenDialog(inbox)
        // Above every destination: a reaction hint must reach the user in a chat too.
        .overlay(alignment: .top) { ReaktionshinweisHost(anzeige: reactionHinweise) }
        .task {
            inbox.onReactionHint = { hinweis in
                // The system push is the channel while the app is not in front; a toast would be invisible.
                guard UIApplication.shared.applicationState == .active else { return }
                reactionHinweise.zeige(hinweis)
            }
            reactionHinweise.onOpen = { hinweis in
                showBookmarks = false
                showSettings = false
                path = [ChatZiel(roomID: hinweis.roomID, focusEventID: hinweis.zielEventID, anlass: UUID())]
            }
        }
    }

    /// Heading of the part below "Neu": the active filter, or "Alle Chats" when nothing is chosen.
    private var restTitel: String {
        let gewaehlt = inbox.filter.filters
        let labels = inbox.gewaehlteLabelNamen.map { "Label " + $0 }
        guard !gewaehlt.isEmpty || !labels.isEmpty else { return "Alle Chats" }
        return (inbox.preferences.filterOrder.sortiert(Array(gewaehlt)).map(\.rawValue) + labels).joined(separator: " · ")
    }

    /// 0 = "Neu", then the list's own sections; the same rule as the Mac's `InboxListCache`. A search draws a room
    /// without messages in the normal list.
    static func bucket(_ room: RoomSummary, zeigtNeu: Bool, searching: Bool) -> Int {
        if zeigtNeu, room.isNew { return 0 }
        return switch InboxSection.drawn(room.section, searching: searching) {
        case .active: 1
        case .noMessages: 2
        case .history: 3
        }
    }

    /// One way in: the button beside the search. The assistant stays a chat, not an overlay (N15). A second tap
    /// while the assistant is already the top of the stack must not put another assistant chat on it.
    private func oeffneAssistent() {
        guard path.last?.roomID != AssistantController.route else { return }
        path.append(ChatZiel(roomID: AssistantController.route))
    }

    private func chatZeile(_ room: RoomSummary, inNew: Bool = false) -> some View {
        NavigationLink(value: ChatZiel(roomID: room.id)) {
            PhoneChatRow(room: room, tippt: inbox.tippt(roomID: room.id),
                         marken: inbox.preferences.labels.marken(fuer: room.id)).equatable()
        }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                // Same way as every other chat: the sweep reads any chat with something unread, also a group whose
                // unread events the SDK reports only as notification count; a held Neu row offers the same way out.
                if room.hasUnread || inNew, !room.isInvite {
                    Button {
                        Task { _ = await inbox.markRead(room.id) }
                    } label: {
                        Label("Gelesen", systemImage: "checkmark.circle")
                    }
                    .tint(Theme.cyan)
                }
            }
            .listRowBackground(GlitchZeilenHintergrund(id: room.id, fuellung: room.isFollowed ? Theme.cyan.opacity(0.1)
                : Color(hexString: ServiceCatalog.service(id: room.network.serviceID)?.tintHex ?? "6B7280").opacity(0.06)))
            .contextMenu {
                ChatAktionMenu(inbox: inbox, room: room, inNew: inNew)
                if !room.isInvite {
                    Button(room.isFollowed ? "Nicht als gefolgt führen" : "Als gefolgt markieren",
                           systemImage: "dot.radiowaves.up.forward") {
                        inbox.setFollowed(room.id, !room.isFollowed)
                    }
                }
                let immer = inbox.alwaysNotifies(room.id)
                Button(immer ? "Nicht mehr immer melden" : "Immer melden", systemImage: immer ? "bell.slash" : "bell.badge") {
                    Task { await inbox.setAlwaysNotifies(room.id, !immer) }
                }
                if !room.isInvite, !room.isStatusFeed {
                    Button("Labels", systemImage: "tag") { labelBlattRaum = room.id }
                }
            }
            .swipeActions(edge: .leading) {
                Button { Task { await inbox.setFavourite(room.id, !room.isFavourite) } } label: {
                    Label(room.isFavourite ? "Lösen" : "Anheften", systemImage: "pin")
                }.tint(Theme.cyan)
            }
            .swipeActions(edge: .trailing) {
                Button { Task { await inbox.setArchived(room.id, !room.isArchived) } } label: {
                    Label("Archiv", systemImage: "archivebox")
                }.tint(.orange)
                Button { inbox.requestChatAction(room.isMuted ? .unmute : .mute, on: room.id) } label: {
                    Label("Stumm", systemImage: "bell.slash")
                }.tint(.gray)
                if !room.isInvite, !room.isStatusFeed {
                    Button { labelBlattRaum = room.id } label: {
                        Label("Labels", systemImage: "tag")
                    }.tint(Theme.cyan)
                }
            }
    }
}

private extension View {
    /// The chips are the head of the list: as long as a row of it is on screen the first chat is in sight, and the
    /// user counts as being at the top for `InboxRowOrder`. On the rows themselves, so a chat that opens and closes
    /// over the middle of the list changes nothing.
}

/// What the inbox has to tell before its rows: a change that failed, or a login that has to be renewed.
private struct PhoneHinweis: View {
    let text: String
    let symbol: String
    let aktion: String
    let handeln: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Theme.error)
            Text(text).font(.footnote).foregroundStyle(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(aktion, action: handeln)
                .buttonStyle(PhoneChipStil(aktiv: true))
                .accessibilityIdentifier("inbox.hinweis.aktion")
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

/// Marks a chat the user only reads along. A word, not a colour alone, so it also holds in the calm display.
private struct PhoneGefolgtMarke: View {
    var body: some View {
        Text("GEFOLGT")
            .font(.system(size: 9, weight: .heavy, design: .monospaced))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(GlitchForm(stufe: 2, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.cyan))
            .fixedSize()
    }
}

/// Heading of the "Neu" section: count, chevron and a tap target for folding it away. The memory is the device
/// preference, so the section keeps its state across launches.
private struct PhoneNeuKopf: View {
    let anzahl: Int
    let eingeklappt: Bool
    let umschalten: () -> Void

    var body: some View {
        Button(action: umschalten) {
            HStack(spacing: 6) {
                Image(systemName: eingeklappt ? "chevron.right" : "chevron.down")
                    .font(.caption2.bold())
                Text("Neu").font(.footnote.weight(.semibold)).textCase(nil)
                Text("\(anzahl)")
                    .font(.caption2.weight(.heavy))
                    .foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 6).frame(minHeight: 18)
                    .background(Capsule().fill(Theme.magenta))
                Spacer()
            }
            .foregroundStyle(Theme.cyan)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Neu, \(anzahl) Chats")
        .accessibilityValue(eingeklappt ? "eingeklappt" : "ausgeklappt")
        .accessibilityHint("Blendet den Abschnitt ein oder aus")
        .accessibilityIdentifier("inbox.neuKopf")
    }
}

private struct PhoneChipStil: ButtonStyle {
    let aktiv: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: aktiv ? .semibold : .regular))
            .foregroundStyle(aktiv ? Theme.onAccent : Theme.textSecondary)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(GlitchForm(stufe: 3, ruhig: RuhigeDarstellung.shared.istAktiv).fill(aktiv ? Theme.cyan : .clear))
            .overlay(GlitchForm(stufe: 3, ruhig: RuhigeDarstellung.shared.istAktiv).stroke(aktiv ? .clear : Theme.line))
            .contentShape(Rectangle())
    }
}

struct PhoneProfileSheet: View {
    @Environment(InboxModel.self) private var inbox
    @Environment(\.dismiss) private var dismiss
    let roomID: String

    private var summary: RoomSummary? { inbox.rooms.first { $0.id == roomID } }

    var body: some View {
        VStack(spacing: 12) {
            PhoneRoomAvatar(roomID: roomID, name: summary?.name ?? "?", size: 96)
            Text(summary?.name ?? roomID).font(.title3.bold())
            Text(summary?.network.displayName ?? "Matrix").font(.caption.bold()).foregroundStyle(Theme.cyan)
            if let count = summary?.memberCount, count > 0 {
                Text("\(count) Mitglieder").font(.caption).foregroundStyle(Theme.textSecondary)
            }
            if summary?.isEncrypted == true {
                Label("Ende-zu-Ende verschlüsselt", systemImage: "lock.fill").font(.caption2).foregroundStyle(Theme.textSecondary)
            }
            if summary?.isGroup == true {
                Label("Gruppe", systemImage: "person.3.fill").font(.caption2).foregroundStyle(Theme.textSecondary)
            }
            Text(roomID).font(.system(size: 9)).foregroundStyle(Theme.textSecondary)
            Button("Schließen") { dismiss() }.padding(.top, 6)
        }
        .padding(24)
    }
}

struct PhoneStoryFeed: View {
    @Environment(InboxModel.self) private var inbox
    let conversation: ConversationModel
    @Environment(\.scenePhase) private var phase
    /// The story this opening starts at, decided once from the seen state (marking the feed seen must not move it).
    @State private var startID: String?
    /// Whether `startID` was decided. Undecided = stories still arriving; a decided `nil` means "newest".
    @State private var zielBekannt = false
    @State private var nutzerRollt = false
    @State private var geoeffnet = Date()

    private var stories: [ChatMessage] {

        conversation.rows.compactMap { row in
            guard case .message(let message) = row, StatusStoryState.istStory(message.kind) else { return nil }
            return message
        }
    }

    /// Row ids in timeline order (oldest first); the scroll target is one of these and equals the card's `.id`.
    private var storyIDs: [String] { stories.map(\.id) }
    private var storyEventIDs: [String?] { stories.map(\.eventID) }

    /// The feed opens at its first unseen story, else at its newest. Pictures and videos only get their height once
    /// they are loaded, so a single scroll would leave the feed at the top of a growing list. The opening repeats over
    /// the next frames and on every content height change in its short window; the reader's own scroll ends it at once.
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

    /// Decides the start with a proved read state: a seen story above the target or the start of the history. Until
    /// then it loads older stories and stays at the newest; the top of the loaded window never becomes the target.
    private func entscheide(_ proxy: ScrollViewProxy) async {
        guard !zielBekannt, !nutzerRollt else { return }
        var seiten = 0
        let warten = Date().addingTimeInterval(10)
        while stories.isEmpty, !nutzerRollt, Date() < warten {
            try? await Task.sleep(for: .milliseconds(60))
        }
        let frist = Date().addingTimeInterval(120)
        while !nutzerRollt, Date() < frist {
            let entscheidung = inbox.statusStartposition(zeilen: storyIDs, ereignisse: storyEventIDs,
                                                         reachedStart: conversation.reachedStart)
            #if DEBUG
            if ProcessInfo.processInfo.environment["MN_LABOR_STARTPOSITION"] != nil {
                print("labor.entscheidung raum=\(conversation.roomID) erste=\(storyEventIDs.first ?? "-") letzte=\(storyEventIDs.last ?? "-") anzahl=\(storyIDs.count) gesehen=\(inbox.labStatusSeenCount) anfang=\(conversation.reachedStart ? 1 : 0) entscheidung=\(entscheidung)")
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
                if conversation.isLoadingOlder {
                    try? await Task.sleep(for: .milliseconds(100))
                    continue
                }
                guard seiten < 4 else {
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

    /// The target stands: the short opening window starts now and the loaded stories count as seen. Marking seen
    /// after the decision must not move the target out from under the scroll.
    private func beendeOeffnung() {
        zielBekannt = true
        geoeffnet = Date()
        markiereGesehen()
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 16) {
                    ForEach(stories) { story in
                        PhoneStoryCard(story: story, conversation: conversation).id(story.id)
                    }
                    Color.clear.frame(height: 1).id("story-bottom")
                }
                .padding(.horizontal, 12).padding(.vertical, 14)
                .verlaufUnten()
            }
            // Opens and grows at its newest story; a short feed stands at the bottom by layout (`verlaufUnten`).
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .simultaneousGesture(DragGesture(minimumDistance: 5).onChanged { _ in nutzerRollt = true })
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
                springe(proxy)
            }
            .onAppear {
                // Until the target is proved the feed stays at its newest story, never at the top of the loaded window.
                springe(proxy)
                if phase == .active { Task { await conversation.markRead() } }
                Task { await entscheide(proxy) }
            }
            .onChange(of: stories.last?.id) {
                springe(proxy)
                if zielBekannt { markiereGesehen() }
            }
            .onChange(of: phase) { _, neu in
                if neu == .active {
                    Task { await conversation.markRead() }
                    if zielBekannt { markiereGesehen() }
                }
            }
        }
    }

    /// Opening the feed is seeing the stories; the local store is the only status-seen state this branch has.
    private func markiereGesehen() {
        let ids = stories.map { $0.eventID ?? $0.id }
        guard !ids.isEmpty else { return }
        inbox.markStatusSeen(roomID: conversation.roomID, eventIDs: ids)
    }
}

struct PhoneStoryCard: View {
    let story: ChatMessage
    let conversation: ConversationModel
    @State private var fileURL: URL?
    @State private var loading = false
    @Environment(PhoneMedienOeffner.self) private var medien: PhoneMedienOeffner?

    private var fileName: String {
        switch story.kind {
        case .image(let n), .video(let n), .file(let n), .audio(let n): n
        default: ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                PhoneRoomAvatar(roomID: conversation.roomID, name: story.senderName, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(story.senderName).font(.caption.bold())
                    Text(story.timestamp.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
            }
            switch story.kind {
            case .image:
                PhoneImage(message: story, conversation: conversation)
            case .video:
                Button { medien?.oeffnen(story, in: conversation) } label: {
                    ZStack {
                        PhoneVideoThumbnail(messageID: story.id, conversation: conversation, message: story)
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 46))
                            .foregroundStyle(.white, Theme.cyan)
                            .shadow(radius: 5)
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
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.video")
            case .audio, .file:
                Label(fileName, systemImage: "doc").font(.caption).foregroundStyle(Theme.cyan)
            default:
                EmptyView() // a text status: its body below is the story
            }
            if !story.body.isEmpty {
                // The text of a chat bubble: links open in the browser and keep their colour.
                EntschluesselungsText(text: story.body, aktiv: false)
                    .font(.subheadline).foregroundStyle(Theme.textPrimary)
                    .accessibilityIdentifier("story.text")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.bgSurface))
    }
}

struct PhoneVideoBubble: View {
    let message: ChatMessage
    let conversation: ConversationModel
    let fileName: String
    @Environment(PhoneMedienOeffner.self) private var medien: PhoneMedienOeffner?

    var body: some View {
        if message.istGifVideo {
            ChatGifVideo(message: message, conversation: conversation, maxSize: 260,
                         accessibilityLabel: "GIF öffnen") {
                medien?.oeffnen(message, in: conversation)
            }
        } else {
            let masse = VideoVorschauRegel.masse(fuer: message.bildGroesse)
            VideoVorschau(message: message, conversation: conversation,
                          breite: masse.width, hoehe: masse.height) {
                VideoMetazeile(message: message)
            }
            .contentShape(Rectangle())
            .onTapGesture { medien?.oeffnen(message, in: conversation) }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default) { medien?.oeffnen(message, in: conversation) }
            .accessibilityLabel("Video öffnen")
            .accessibilityIdentifier("message.video")
        }
    }
}

struct PhoneVideoThumbnail: View {
    let messageID: String
    let conversation: ConversationModel
    /// Only a story passes the message: it may draw a still from the film when the event carries no thumbnail.
    /// Chat bubbles leave it nil and keep their placeholder instead of downloading the whole video.
    var message: ChatMessage?
    @State private var image: UIImage?
    @State private var fehler = false
    @State private var neuversuch = MedienNeuversuch()

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxWidth: 260, maxHeight: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            } else {
                // The same placeholder as every other medium; a failed still can be tried again.
                MedienPlatzhalter(art: .video, lage: fehler ? .fehler : .laedt,
                                  groesse: CGSize(width: 220, height: 160),
                                  aufErneutLaden: fehler ? { erneutLaden() } : nil)
            }
        }
        .task(id: "\(messageID)-\(conversation.medienStand(fuer: messageID))-\(neuversuch.kennung)") { await lade() }
    }

    private func erneutLaden() {
        fehler = false
        neuversuch.erneut()
    }

    private func lade() async {
        if let data = await conversation.thumbnail(for: messageID), let bild = UIImage(data: data) {
            image = bild
            return
        }
        guard let message, case .video = message.kind else {
            fehler = true
            return
        }
        if let data = await conversation.videoFrame(for: message), let bild = UIImage(data: data) {
            image = bild
        } else {
            fehler = true
        }
    }
}

struct PhoneBookmarksView: View {
    @Environment(InboxModel.self) private var inbox
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(inbox.bookmarks) { bookmark in
                    Button {
                        inbox.selectRoom(id: bookmark.roomID)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(bookmark.roomName).font(.caption.bold()).foregroundStyle(Theme.cyan)
                                Text(bookmark.sender).font(.caption2).foregroundStyle(Theme.textSecondary)
                                Spacer()
                                Text(bookmark.timestamp.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2).foregroundStyle(Theme.textSecondary)
                            }
                            Text(bookmark.body).font(.subheadline).lineLimit(3)
                        }
                    }
                    .swipeActions {
                        Button("Entfernen", role: .destructive) { inbox.removeBookmark(id: bookmark.id) }
                    }
                }
            }
            .overlay {
                if inbox.bookmarks.isEmpty {
                    ContentUnavailableView("Keine Lesezeichen", systemImage: "bookmark", description: Text("Langdruck auf eine Nachricht → Merken."))
                }
            }
            .navigationTitle("Gespeichert (\(inbox.bookmarks.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Schließen") { dismiss() } } }
        }
    }
}

/// One message picked for „Weiterleiten“ and the chat it stands in.
struct PhoneWeiterleitung: Identifiable {
    let message: ChatMessage
    let conversation: ConversationModel
    var id: String { message.id }
}

struct PhoneForwardPicker: View {
    @Environment(InboxModel.self) private var inbox
    @Environment(\.dismiss) private var dismiss
    /// The message to forward, text or attachment (`Weiterleitung.art`), and the chat it stands in.
    let message: ChatMessage
    let conversation: ConversationModel
    @State private var query = ""

    private var rooms: [RoomSummary] {
        let all = inbox.rooms.filter { !$0.isInvite }
        guard !query.isEmpty else { return Array(all.prefix(60)) }
        return all.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List(rooms) { room in
                Button {
                    Task { await conversation.weiterleiten(message, an: room.id, ueber: inbox) }
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(room.displayName).font(.body.weight(.semibold))
                        Text(room.network.displayName).font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                }
            }
            .searchable(text: $query, prompt: "Chat suchen")
            .navigationTitle("Weiterleiten an")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Abbrechen") { dismiss() } } }
        }
    }
}

struct PhoneGallery: View {
    let conversation: ConversationModel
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
        NavigationStack {
            ScrollView {
                if media.isEmpty {
                    ContentUnavailableView("Keine Medien", systemImage: "photo.on.rectangle", description: Text("In diesem Chat gibt es noch keine Anhänge."))
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 6)], spacing: 6) {
                        ForEach(media) { message in
                            PhoneMessageContent(message: message, conversation: conversation)
                                .frame(maxWidth: 120, maxHeight: 120, alignment: .leading)
                                .clipped()
                        }
                    }
                    .padding()
                }
            }
            .phoneMedienScrollWache()
            .navigationTitle("Medien (\(media.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Schließen") { dismiss() } } }
        }
        .phoneMedienBuehne(conversation)
    }
}

struct PhoneMessageContent: View {
    @Environment(InboxModel.self) private var inbox
    let message: ChatMessage
    let conversation: ConversationModel
    /// Just arrived while this chat was open: the text builds up once.
    var animiert = false

    /// Ending a poll needs `m.poll.end` at the service; the card shows the button only then.
    private var beendenErlaubt: Bool {
        let netzwerk = conversation.summary?.network ?? .matrix
        let features = inbox.chatActionFacts(conversation.roomID)?.bridge?.features
        return features?.pollEnd ?? TeilenKatalog.kannUmfrageBeenden(netzwerk)
    }

    var body: some View {
        switch message.kind {
        case .image, .sticker:
            VStack(alignment: .leading, spacing: 4) {
                PhoneImage(message: message, conversation: conversation)
                captionView(breite: medienBreite(maxSize: 240, fallback: 180))
            }
            .frame(width: medienBreite(maxSize: 240, fallback: 180), alignment: .leading)
        case .audio(let name):
            PhoneAudio(message: message, conversation: conversation, fileName: name)
        case .video(let name):
            let masse = VideoVorschauRegel.masse(fuer: message.bildGroesse)
            VStack(alignment: .leading, spacing: 4) {
                PhoneVideoBubble(message: message, conversation: conversation, fileName: name)
                captionView(breite: masse.width)
            }
            .frame(width: masse.width, alignment: .leading)
        case .file(let name):
            if message.istKontaktkarte {
                KontaktAusAnhangAnsicht(message: message, conversation: conversation,
                                       name: message.kontaktName ?? "Kontakt")
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    PhoneAttachment(message: message, conversation: conversation, fileName: name)
                    captionView()
                }
            }
        case .redacted:
            Label("Nachricht gelöscht", systemImage: "trash")
                .font(.footnote).italic().foregroundStyle(Theme.textSecondary)
        case .undecryptable:
            SchluesselHinweisAnsicht(notice: message.keyNotice() ?? SchluesselAnzeige.notice(nil, receivedAt: nil),
                                     eigen: message.angezeigtEigen, kompakt: true,
                                     status: conversation.schluesselRettung?.text) {
                Task { await conversation.retryDecryption() }
            }
        case .location:
            if let uri = message.geoURI {
                StandortKarteAnsicht(geoURI: uri, beschreibung: message.standortBeschreibung)
            } else {
                // A location has no picture of its own here: name it instead of showing an empty bubble.
                Label(message.body.isEmpty ? "Standort" : message.body, systemImage: "mappin.and.ellipse")
                    .font(.footnote).foregroundStyle(Theme.cyan)
            }
        case .other(let art):
            if message.umfrage != nil {
                UmfrageKarteAnsicht(message: message, conversation: conversation,
                                    beendenErlaubt: beendenErlaubt)
            } else {
                // An unknown media type keeps a placeholder with what the sender called it, never an empty bubble.
                HStack(spacing: 6) {
                    Image(systemName: "paperclip")
                    Text(message.body.isEmpty ? "Anhang (\(art))" : message.body)
                        .lineLimit(2)
                }
                .font(.footnote).foregroundStyle(Theme.textSecondary)
            }
        case .text, .notice, .emote:
            if Nachrichtenart.nurEmoji(message.body) {
                Text(message.body).font(.system(size: 34)).foregroundStyle(Theme.textPrimary)
            } else if Nachrichtenart.nurLink(message.body) {
                Label {
                    EntschluesselungsText(text: message.body, aktiv: animiert)
                } icon: {
                    Image(systemName: "link").font(.caption2.weight(.semibold))
                }
                .foregroundStyle(Theme.cyan)
            } else {
                EntschluesselungsText(text: message.body.isEmpty ? "Nachricht" : message.blasenText, aktiv: animiert)
                    .foregroundStyle(Theme.textPrimary)
            }
        }
    }

    /// MSC2530 caption in the same bubble as its media, rendered like normal text (links, selection). The file name
    /// is never shown here; `caption` is nil unless the event carried a real caption. Long text is shown whole.
    @ViewBuilder private func captionView(breite: CGFloat? = nil) -> some View {
        if let caption = message.caption, !caption.isEmpty {
            CaptionText(text: caption, maxWidth: breite)
                .padding(.horizontal, 2)
        } else if let link = message.originalLink {
            OriginalLinkZeile(link: link, maxWidth: breite)
                .padding(.horizontal, 2)
        }
    }

    private func medienBreite(maxSize: CGFloat, fallback: CGFloat) -> CGFloat {
        guard let groesse = message.bildGroesse, groesse.width > 0, groesse.height > 0 else { return fallback }
        let skala = min(1, maxSize / max(groesse.width, groesse.height))
        return (groesse.width * skala).rounded()
    }
}

/// Several pictures/videos in one bubble. Tiles open the shared viewer; a long press on a tile reacts to or deletes
/// that single picture. The bubble's own reaction row sits below the grid, never over a tile.
struct PhoneAlbumBubble: View {
    @Environment(InboxModel.self) private var inbox
    @Environment(PhoneMedienOeffner.self) private var medien: PhoneMedienOeffner?
    let nachrichten: [ChatMessage]
    let gruppe: Nachrichtengruppe?
    let conversation: ConversationModel
    /// Width of the message column; the album takes 82 % of it and never grows past the board's cap.
    var spaltenBreite: CGFloat = 0

    @State private var alleReaktionen = false
    @State private var loeschKandidat: ChatMessage?
    @State private var loeschGrenze: String?

    private var erste: ChatMessage { nachrichten[0] }
    private var letzte: ChatMessage { nachrichten[nachrichten.count - 1] }

    /// 82 % of the measured message column (320 pt at 390 screen), never the screen width. The album row reads the
    /// same value to place the reply arrow at the album's leading edge.
    static func albumBreite(spaltenBreite: CGFloat) -> CGFloat {
        AlbumRasterLayout.breite(container: spaltenBreite > 0 ? spaltenBreite : 390, plattform: .telefon)
    }

    private var albumBreite: CGFloat { Self.albumBreite(spaltenBreite: spaltenBreite) }

    private var regel: Reaktionsregel {
        Reaktionsregel.regel(network: conversation.summary?.network ?? .matrix,
                             bridge: inbox.chatActionFacts(conversation.roomID)?.bridge)
    }

    var body: some View {
        VStack(alignment: erste.angezeigtEigen ? .trailing : .leading, spacing: 4) {
            if gruppe?.zeigtAbsender ?? true {
                Text(erste.senderName).font(.caption.bold()).foregroundStyle(Theme.cyan)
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
                            },
                            onAlle: { alleReaktionen = true })
                if let unterschrift = letzte.caption, !unterschrift.isEmpty {
                    CaptionText(text: unterschrift, maxWidth: albumBreite - 18)
                        .padding(.horizontal, 9)
                }
            }
            .padding(AlbumRasterLayout.rand)
            .frame(width: albumBreite + AlbumRasterLayout.kontur, alignment: .leading)
            .background(GlitchBlasenHintergrund(id: "album-\(erste.id)", eigen: erste.angezeigtEigen, ausblenden: true,
                                                raumID: conversation.roomID, absenderID: erste.senderID,
                                                spitze: gruppe?.endet ?? false))
            .overlay(alignment: erste.angezeigtEigen ? .bottomTrailing : .bottomLeading) {
                if !letzte.reactions.isEmpty {
                    ReaktionsAbzeichen(reaktionen: letzte.reactions) { key in
                        Task { await conversation.toggleReaction(key, on: letzte) }
                    }
                    .offset(x: erste.angezeigtEigen ? ReaktionsAbzeichenLayout.seitenVersatz : -ReaktionsAbzeichenLayout.seitenVersatz)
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
        .sheet(isPresented: $alleReaktionen) {
            ReaktionsAuswahl(regel: regel,
                             onWaehle: { emoji in
                                 alleReaktionen = false
                                 Task { await conversation.toggleReaction(emoji, on: letzte) }
                             },
                             onSchliessen: { alleReaktionen = false })
                .presentationDetents([.medium, .large])
        }
        // A tile's long press reacts to that picture; the album as a whole is answered by the swipe or VoiceOver.
        .accessibilityAction(named: "Antworten") { conversation.replyingTo = letzte }
        .accessibilityAction(named: "Reagieren") { alleReaktionen = true }
    }
}

struct PhoneAudio: View {
    let message: ChatMessage
    let conversation: ConversationModel
    let fileName: String
    @State private var transcript: String?
    @State private var transcribing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            SprechnachrichtAnsicht(id: message.id, dauer: message.voiceNote?.duration,
                                   wellenform: message.voiceNote?.waveform, name: MedienName.sicher(fileName), eigen: message.angezeigtEigen,
                                   folge: { id in
                                       Sprachfolge.eintrag(nach: id, in: conversation.rows) { nachricht, dateiname in
                                           await conversation.mediaFile(for: nachricht, fileName: dateiname)
                                       }
                                   }) {
                await conversation.mediaFile(for: message, fileName: fileName.isEmpty ? "audio.m4a" : fileName)
            }
            if let transcript {
                Text(transcript).font(.caption).italic().foregroundStyle(Theme.textPrimary)
            } else {
                Button(transcribing ? "Wird transkribiert …" : "In Text umwandeln") { transcribe() }
                    .font(.caption).buttonStyle(.plain).foregroundStyle(Theme.cyan)
                    .disabled(transcribing)
                    .accessibilityIdentifier("message.transcribe")
            }
        }
        .task(id: Abschrift.schluessel(message)) {
            // A stored transcript is shown at once, also after a restart.
            if transcript == nil {
                transcript = await conversation.abschriftAblage.text(fuer: Abschrift.schluessel(message))
            }
            #if DEBUG
            if ProcessInfo.processInfo.environment["MN_DEBUG_TRANSCRIBE"] == "1" { transcribe() }
            if ProcessInfo.processInfo.environment["MN_DEBUG_ABSCHRIFT_ZEILE"] == message.id,
               let text = ProcessInfo.processInfo.environment["MN_DEBUG_ABSCHRIFT"] {
                // Lab only: writes an invented transcript through the real store, so a second start shows it.
                await conversation.abschriftAblage.speichere(text, eventID: Abschrift.schluessel(message),
                                                             roomID: conversation.roomID)
                transcript = text
            }
            #endif
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("message.audio")
    }

    private func transcribe() {
        guard !transcribing else { return }
        transcribing = true
        Task {
            defer { transcribing = false }
            // Read before the download and the recognition: a sign-out in that window must reject the late write
            // instead of recreating file and key (B2).
            let lauf = await Abschrift.lauf(in: conversation.abschriftAblage)
            guard let file = await conversation.mediaFile(for: message,
                                                          fileName: fileName.isEmpty ? "audio.m4a" : fileName) else {
                transcript = Abschriftergebnis.fehler(Abschrift.ladefehler).anzeige
                return
            }
            defer { try? FileManager.default.removeItem(at: file) }
            let ergebnis: Abschriftergebnis
            do { ergebnis = .text(try await OnDeviceTranscribe.text(fileURL: file)) }
            catch { ergebnis = .fehler(error.localizedDescription) }
            transcript = ergebnis.anzeige
            // Only a real text is stored; an error never enters the cache (Abschrift).
            if let text = Abschrift.speicherbar(ergebnis) {
                await Abschrift.speichere(text, fuer: message, roomID: conversation.roomID, lauf: lauf,
                                          in: conversation.abschriftAblage)
            }
        }
    }
}

struct PhoneAttachment: View {
    let message: ChatMessage
    let conversation: ConversationModel
    let fileName: String
    @Environment(PhoneMedienOeffner.self) private var medien: PhoneMedienOeffner?

    var body: some View {
        // A tap opens; no Button, so the row's long press reaches the reactions (Nachtrag 2).
        HStack(spacing: 8) {
            Image(systemName: AnhangAnzeige.symbol(mime: message.mediaMime, name: fileName))
                .font(.body.weight(.semibold))
            VStack(alignment: .leading, spacing: 1) {
                Text(fileName.isEmpty ? "Anhang" : MedienName.sicher(fileName))
                    .lineLimit(2)
                HStack(spacing: 4) {
                    if let typ = AnhangAnzeige.typName(mime: message.mediaMime, name: fileName) {
                        Text(typ)
                    }
                    if let groesse = AnhangAnzeige.groesse(message.mediaSize) {
                        Text("· \(groesse)")
                    }
                }
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
            }
            Text("Öffnen").font(.caption2).foregroundStyle(Theme.textSecondary)
        }
        .foregroundStyle(Theme.cyan)
        .contentShape(Rectangle())
        .onTapGesture { medien?.oeffnen(message, in: conversation) }
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default) { medien?.oeffnen(message, in: conversation) }
        .accessibilityLabel(fileName.isEmpty ? "Anhang öffnen" : "\(fileName) öffnen")
        .accessibilityIdentifier("message.file")
    }
}

struct PhoneImage: View {
    let message: ChatMessage
    let conversation: ConversationModel
    @Environment(PhoneMedienOeffner.self) private var medien: PhoneMedienOeffner?

    private var dateiname: String {
        if case .image(let name) = message.kind { return MedienName.sicher(name) }
        return "Bild"
    }

    var body: some View {
        ChatBildAnsicht(message: message, conversation: conversation, maxSize: 240,
                        fallbackSize: CGSize(width: 180, height: 120),
                        accessibilityLabel: "Bild \(dateiname) öffnen") {
            medien?.oeffnen(message, in: conversation)
        }
    }
}

struct PhoneRoomAvatar: View {
    @Environment(InboxModel.self) private var inbox
    let roomID: String
    let name: String
    var size: CGFloat = 46
    @State private var data: Data?

    var body: some View {
        Group {
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: size, height: size).clipShape(GlitchForm.kachel(size))
            } else {
                Avatar(name: name, seed: roomID, size: size)
            }
        }
        .task(id: roomID) { data = await inbox.avatarData(for: roomID) }
    }
}

/// A story feed in the phone list: the newest picture, a ring for unseen stories and, for a film, play mark
/// and duration. The unseen count stays in the list; it never reaches the app badge.
struct PhoneStatusRow: View, Equatable {
    @Environment(InboxModel.self) private var inbox
    let room: RoomSummary

    static func == (lhs: PhoneStatusRow, rhs: PhoneStatusRow) -> Bool { lhs.room == rhs.room }

    var body: some View {
        let preview = inbox.statusPreview(for: room.id)
        let unseen = preview?.unseen ?? 0
        HStack(spacing: 12) {
            ZStack {
                if let data = preview?.image, let bild = UIImage(data: data) {
                    Image(uiImage: bild).resizable().scaledToFill()
                        .frame(width: 46, height: 46).clipShape(GlitchForm.kachel(46))
                } else {
                    PhoneRoomAvatar(roomID: room.id, name: room.displayName, size: 46)
                }
                GlitchAvatarRing(groesse: 46, abstand: 1, band: 2, farbe: StatusDarstellung.ring(unseen: unseen))
                    .frame(width: 52, height: 52)
                if preview?.isVideo == true {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.white, Theme.cyan)
                        .shadow(radius: 3)
                    if let dauer = StatusDarstellung.dauer(preview?.duration) {
                        Text(dauer)
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 3).padding(.vertical, 1)
                            .background(Capsule().fill(.black.opacity(0.65)))
                            .offset(y: 14)
                    }
                }
            }
            .frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(room.displayName).font(.body.weight(.semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Text("STATUS")
                        .font(.system(size: 8, weight: .heavy, design: .monospaced))
                        .foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(GlitchForm(stufe: 2, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.cyan))
                    Spacer(minLength: 4)
                    if let ts = room.anzeigezeit {
                        Text(ts.inboxLabel).font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                }
                HStack(spacing: 6) {
                    Text(room.previewLine.isEmpty ? "Status-Updates ansehen" : room.previewLine)
                        .font(.subheadline).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    Spacer(minLength: 4)
                    if unseen > 0 {
                        Text("\(unseen) neu")
                            .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                            .foregroundStyle(Theme.cyan)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(room.displayName), Status-Feed, \(unseen) neu")
        .accessibilityValue(preview?.image == nil ? "ohne Bild" : "Vorschaubild")
        .task {
            if preview?.needsVideoFrame == true {
                await inbox.loadStatusVideoFrame(roomID: room.id)
            }
        }
    }
}

struct PhoneChatRow: View, Equatable {
    let room: RoomSummary
    var tippt = false
    /// The chat's labels as a value: a label on another chat leaves this row alone.
    var marken: LabelMarken = .leer

    static func == (lhs: PhoneChatRow, rhs: PhoneChatRow) -> Bool {
        lhs.room == rhs.room && lhs.tippt == rhs.tippt && lhs.marken == rhs.marken
    }

    var body: some View {
        HStack(spacing: 12) {
            PhoneRoomAvatar(roomID: room.id, name: room.displayName, size: 46)
                .overlay(alignment: .bottomTrailing) {
                    ServiceTile(service: ServiceCatalog.service(id: room.network.serviceID), size: 18)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.bgSurface, lineWidth: 2))
                        .offset(x: 3, y: 3)
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(room.displayName).font(.body.weight((room.rowUnread > 0 || room.showsMentionHighlight) ? .semibold : .regular)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Spacer()
                    if room.isImported {
                        Text("Verlauf").font(.caption2).foregroundStyle(Theme.textSecondary)
                    } else if let ts = room.anzeigezeit {
                        Text(ts.inboxLabel).font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                }
                HStack(spacing: 6) {
                    // In the preview's line, not the name's: the name is what tells followed chats apart.
                    if room.isFollowed { PhoneGefolgtMarke() }
                    Text(tippt ? Tippanzeige.liste : room.rowLine)
                        .font(.subheadline)
                        .foregroundStyle(tippt ? Theme.cyan : Theme.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    if room.showsUnreadDot {
                        // Muted: a quiet dot, no number; a direct mention in a group adds the small @.
                        HStack(spacing: 3) {
                            if room.showsMentionHighlight {
                                Text("@").font(.system(size: 10, weight: .heavy, design: .monospaced))
                                    .foregroundStyle(Theme.magenta)
                            }
                            Circle().fill(Theme.magenta).frame(width: 7, height: 7)
                        }
                        .accessibilityLabel(room.showsMentionHighlight ? "Erwähnung, stumm" : "ungelesen, stumm")
                    } else if room.rowUnread > 0 {
                        Text("\(room.rowUnread)").font(.system(size: 11, weight: .heavy, design: .monospaced)).foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 6).frame(minHeight: 18).background(GlitchForm(stufe: 3, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.magenta))
                    }
                }
                LabelMarkenZeile(marken: marken, groesse: 11).padding(.top, 1)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(room.displayName), \(room.network.displayName), \(room.isInvite ? "Einladung" : "\(room.badgeUnread) ungelesen"), \(room.rowLine)\(marken.istLeer ? "" : ", Labels " + marken.alleNamen)")
    }
}


/// In-app camera sheet: takes a photo or records a video and hands the file back.
struct CameraPicker: UIViewControllerRepresentable {
    let onCapture: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        picker.videoQuality = .typeHigh
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let video = info[.mediaURL] as? URL {
                let target = FileManager.default.temporaryDirectory
                    .appendingPathComponent("pling-source-kamera-\(UUID().uuidString).mov")
                if (try? FileManager.default.copyItem(at: video, to: target)) != nil {
                    parent.onCapture(target)
                }
            } else if let image = info[.originalImage] as? UIImage,
                      let data = image.jpegData(compressionQuality: 0.9) {
                let target = FileManager.default.temporaryDirectory
                    .appendingPathComponent("pling-source-kamera-\(UUID().uuidString).jpg")
                try? data.write(to: target)
                parent.onCapture(target)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
