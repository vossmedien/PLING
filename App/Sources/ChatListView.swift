import AppKit
import MNCore
import MNMatrix
import SwiftUI
import os

struct ChatListView: View {
    @Environment(AppModel.self) private var model
    @State private var showAllHits = false
    @State private var showBookmarks = false
    @State private var neuAnmelden = false
    /// Memoised room/chat merge so the list body does not sort on every evaluation.
    @State private var listCache = InboxListCache()
    /// The open chat for the list's order, followed outside this body (`OffenerChatAnker`).
    @State private var anker = OffenerChatAnker()
    @State private var abseitsVomAnfang = false
    @State private var einklappen = LeistenEinklappen()
    @FocusState private var searchFocused: Bool

    /// The "Nachrichten" tile shows only the chips Apple's database can answer; a choice made elsewhere stays
    /// until it is lifted there, so a hidden "Ungelesen" does not empty the native chats.
    private var imOnlySelection: InboxFilterSelection {
        InboxFilterSelection(model.inbox.filter.filters.intersection(InboxFilterOrder.nachrichtenFilter))
    }

    private var chipAuswahl: InboxFilterSelection {
        model.inbox.imOnly ? imOnlySelection : model.inbox.filter
    }

    /// Heading of the part below "Neu": the active filter, or "Alle Chats" when nothing is chosen.
    private var restTitel: String {
        if model.inbox.imOnly { return "Nachrichten" }
        let gewaehlt = model.inbox.filter.filters
        let labels = model.inbox.gewaehlteLabelNamen.map { "Label " + $0 }
        guard !gewaehlt.isEmpty || !labels.isEmpty else { return "Alle Chats" }
        return (model.inbox.preferences.filterOrder.sortiert(Array(gewaehlt)).map(\.rawValue) + labels).joined(separator: " · ")
    }

    /// iMessage chats under the same filter and search as the rooms next to them.
    private var sichtbareChats: [IMChat] {
        // A service tile shows that service only.
        guard model.inbox.networkFilter.isEmpty else { return [] }
        // A focus profile shows only its services and cannot name iMessage; the "Nachrichten" tile stays the way in.
        guard model.inbox.imOnly || model.inbox.preferences.activeProfile == nil else { return [] }
        let suche = model.inbox.search.trimmingCharacters(in: .whitespaces).lowercased()
        // Apple's database knows no read, mention, archive or followed state: such a choice shows no native chats.
        guard chipAuswahl.filters.isSubset(of: [.groups, .direct]) else { return [] }
        // Apple's chats carry no labels either.
        guard model.inbox.imOnly || model.inbox.filter.nurBekannteLabels(model.inbox.preferences.labels).labels.isEmpty else { return [] }
        let gruppen = chipAuswahl.contains(.groups), direkt = chipAuswahl.contains(.direct)
        var chats = model.nativeMessages.chats
        // Group and direct are one property: both chosen means both kinds.
        if gruppen != direkt { chats = chats.filter { $0.isGroup == gruppen } }
        return suche.isEmpty ? chats : chats.filter { $0.searchText.contains(suche) }
    }

    /// The services chosen in the service row, in rail order; empty means every service.
    private var kopfEintraege: [ServiceLoginRef] {
        model.inbox.filterableServiceEntries.filter { model.inbox.isServiceFiltered($0) }
    }

    private var kopfNetzwerke: [Network] {
        var seen = Set<Network>()
        return kopfEintraege.map(\.network).filter { seen.insert($0).inserted }
    }

    private var kopfTitel: String {
        guard kopfEintraege.count == 1, let entry = kopfEintraege.first else {
            return kopfNetzwerke.count == 1 ? kopfNetzwerke[0].displayName : "Posteingang"
        }
        return entry.loginID == nil ? entry.network.displayName : model.inbox.displayName(for: entry)
    }

    /// The one tile the head belongs to, when exactly one service (or one of its logins) is chosen.
    private var gewaehlteKachel: DienstEintrag? {
        guard kopfNetzwerke.count == 1, let network = kopfNetzwerke.first else { return nil }
        // Several logins at once: the head names no single account, so it gets no account control.
        guard model.inbox.loginFilter.count <= 1 else { return nil }
        let loginID = model.inbox.loginFilter.first
        // No login filter: only the service's login-less entry carries the head, never an arbitrary login.
        return model.dienstKacheln.first { $0.nativ != nil && $0.network == network && $0.nativ?.loginID == loginID }
    }

    var body: some View {
        #if DEBUG
        let _ = SyncLaborZaehler.zaehle("chatliste")
        #endif
        let _ = Chatwechselmessung.koerper("chatliste")
        @Bindable var inbox = model.inbox
        VStack(alignment: .leading, spacing: 0) {
            OffenerChatFolger(anker: anker)
            HStack(spacing: 8) {
                if inbox.imOnly {
                    Image("imessage").resizable().frame(width: 22, height: 22)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                } else if kopfNetzwerke.count == 1, let network = kopfNetzwerke.first {
                    ServiceTile(service: ServiceCatalog.service(id: network.serviceID), size: 22)
                }
                GlitchTitel(inbox.imOnly ? "Nachrichten" : kopfTitel)
                    .font(.system(size: 24, weight: .bold, design: .monospaced))
                    .lineLimit(1).minimumScaleFactor(0.7).layoutPriority(1)
                    .accessibilityValue(kopfNetzwerke.count > 1 ? "\(kopfNetzwerke.count) Dienste gewählt" : "")
                Spacer()
                if let kachel = gewaehlteKachel {
                    if kachel.hatBeideSeiten {
                        // One tile, two views: the head reaches the other side of the same account.
                        Picker("Ansicht", selection: Binding(
                            get: { DienstAnsicht.chat },
                            set: { neu in
                                if neu == .web { model.wechsleAnsicht(.web, fuer: kachel) }
                            })) {
                            Text("Chat").tag(DienstAnsicht.chat)
                            Text("Web").tag(DienstAnsicht.web)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 118)
                        .help("Zwischen Chats und Web-Ansicht wechseln")
                        .accessibilityIdentifier("inbox.ansicht")
                    } else if let network = kachel.network,
                              ServiceCatalog.service(id: network.serviceID)?.webURL != nil {
                        Button { model.oeffneWeb(kachel) } label: {
                            Image(systemName: "globe")
                                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.cyan)
                                .frame(width: 26, height: 22)
                                .background(Capsule().stroke(Theme.cyan.opacity(0.5)))
                        }
                        .buttonStyle(.plain)
                        .help("Im Web anmelden")
                        .accessibilityIdentifier("inbox.openWeb")
                    }
                }
                Menu {
                    Button { Task { await model.inbox.oeffneNotizen() } } label: {
                        Label("Notizen an mich", systemImage: "note.text")
                    }
                    Button { showBookmarks = true } label: {
                        Label("Gespeicherte Nachrichten", systemImage: "bookmark")
                    }
                    Button { Task { await model.inbox.markAllRead() } } label: {
                        Label("Alle als gelesen", systemImage: "checkmark.circle")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 15)).foregroundStyle(Theme.textSecondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Mehr: Lesezeichen, alle als gelesen")
                .accessibilityLabel("Mehr")
                .accessibilityIdentifier("inbox.more")
                Button { model.showingNewMessage = true } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.cyan)
                        .frame(width: 26, height: 22)
                }
                .buttonStyle(.plain)
                .help("Neue Nachricht (⌘N)")
                .accessibilityLabel("Neue Nachricht")
                .accessibilityIdentifier("inbox.newMessage")
                if case .offline(let grund) = model.inbox.state {
                    Image(systemName: "wifi.exclamationmark").foregroundStyle(Theme.error).help(grund)
                }
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
            .themeKopfInhalt()
            .background { GlitchKopfband(freiLinks: 170, samen: 405, teile: 22) }
            .task {
                #if DEBUG
                if ProcessInfo.processInfo.environment["MN_DEBUG_BOOKMARKS"] == "1" { showBookmarks = true }
                if ProcessInfo.processInfo.environment["MN_DEBUG_NEWMESSAGE"] == "1" { model.showingNewMessage = true }
                #endif
            }
            .sheet(isPresented: $showBookmarks) { BookmarksView() }

            if inbox.isEverythingSilenced() {
                StummHinweis(inbox: inbox, kompakt: true)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }

            if inbox.needsSignIn {
                PostfachHinweis(text: inbox.signInReason ?? "Deine Anmeldung ist abgelaufen. Melde dich neu an.", aktion: "Neu anmelden") {
                    neuAnmelden = true
                }
                .accessibilityIdentifier("inbox.anmeldung")
                .confirmationDialog("Neu anmelden?", isPresented: $neuAnmelden, titleVisibility: .visible) {
                    Button("Neu anmelden", role: .destructive) { Task { await model.inbox.logout() } }
                    Button("Abbrechen", role: .cancel) {}
                } message: {
                    Text("Entwürfe, Lesezeichen und geplante Nachrichten auf diesem Gerät gehen dabei verloren.")
                }
            }
            if let fehler = inbox.errorMessage, model.inbox.state != .signedOut {
                PostfachHinweis(text: fehler, aktion: "OK") { model.inbox.errorMessage = nil }
            }
            if let warnung = inbox.duplicateKeyWarning, !inbox.needsSignIn {
                PostfachHinweis(text: warnung, aktion: "Schließen") { model.inbox.duplicateKeyWarning = nil }
                    .accessibilityIdentifier("inbox.schluesselWarnung")
            }

            // The search and the assistant button are one block: the button sits to the right of the field, in the
            // same flow, so neither an open search nor a keyboard can be covered (docs/design/assistent-knopf).
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.textSecondary)
                    TextField("Suchen", text: $inbox.search).textFieldStyle(.plain).accessibilityIdentifier("inbox.search")
                        .focused($searchFocused)
                        .glitchEingabefeld(fokus: searchFocused, text: inbox.search)
                        .onExitCommand { inbox.search = "" }
                    if !inbox.search.isEmpty {
                        Button { inbox.search = ""; showAllHits = false } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textSecondary)
                        }
                        .buttonStyle(.plain).accessibilityLabel("Suche leeren").accessibilityIdentifier("inbox.search.clear")
                    }
                }
                .font(.system(size: 13))
                .padding(.horizontal, 10).frame(height: 30)
                .frame(maxWidth: .infinity)
                .background(GlitchForm(stufe: 4, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.bgBase))
                .overlay(GlitchForm(stufe: 4, ruhig: RuhigeDarstellung.shared.istAktiv).stroke(searchFocused ? Theme.cyan : Theme.line))

                AssistantButton(isSelected: model.showingAssistant,
                                hasUnread: model.assistant.hasUnreadAnswer) {
                    model.selectedIMChatID = nil
                    model.inbox.selectRoom(id: nil)
                    model.showingCockpit = false
                    model.showingAssistant = true
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 10)

            // The two rows are one block: services above, filters below. Both fold away while the list is read
            // downwards and come back on the way up, so the list keeps the space.
            if !einklappen.eingeklappt {
                DienstLeiste(inbox: model.inbox)
                FilterChipLeiste(inbox: model.inbox, groesse: 12, zeigtNachrichten: true)
                Rectangle().fill(Theme.line).frame(height: 1)
                    .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 8)
            }

            let rooms = model.inbox.visibleRooms
            // Status feeds are WhatsApp stories, not messages: the "Nachrichten" tile shows only chats. They keep
            // their own row whatever their section, so they are read from the unfiltered list.
            let statusRooms: [RoomSummary] = inbox.imOnly ? [] : rooms.filter(\.isStatusFeed)
            // A room without a loaded message is no row; while a search runs, `listedRooms` keeps it so a group
            // without history stays reachable. Opening it loads its history instead of showing a false empty list.
            let chatRooms = model.inbox.listedRooms.filter { !$0.isStatusFeed }
            // Only a real message gives a chat its place, the rest follows below in its own sections.
            // The merge is memoised per input change, so scrolling, typing and sync ticks reuse the
            // sorted rows instead of rebuilding them.
            // Only the open chat keeps its place in "Neu"; every other row sorts normally, also while it is open.
            // Which chat that is comes through the anchor: this body does not read the selection, so a chat switch
            // does not run it; the order follows a moment later (`OffenerChatAnker`).
            let _ = anker.stand
            let offenerChat = anker.kennung
            let merged = listCache.entries(rooms: inbox.imOnly ? [] : chatRooms,
                                           chats: sichtbareChats,
                                           imOnly: inbox.imOnly,
                                           zeigtNeu: inbox.preferences.unreadSection,
                                           gehalten: abseitsVomAnfang,
                                           pinned: offenerChat,
                                           searching: model.inbox.isSearching,
                                           kontext: model.inbox.listContext)
            let neuEntries = merged.new
            let activeEntries = merged.active
            let importedEntries = merged.imported
            let hits = model.inbox.search.count >= 2 ? model.inbox.visibleMessageHits : []
            if inbox.imOnly, model.nativeMessages.chats.isEmpty, let error = model.nativeMessages.error {
                // The "Nachrichten" tile is the direct entry: say why the list stays empty.
                Text(error).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center).padding(16)
                Spacer()
            } else if kopfNetzwerke.count == 1, let network = kopfNetzwerke.first,
                      !model.inbox.serviceNetworks.contains(network), !model.inbox.isBridgeLoggedIn(network) {
                DienstVerbindenHinweis(network: network)
                Spacer()
            } else if neuEntries.isEmpty && statusRooms.isEmpty && activeEntries.isEmpty
                        && importedEntries.isEmpty && hits.isEmpty
                        && model.cockpit.conversations.isEmpty {
                if model.inbox.rooms.isEmpty {
                    PlingLeerzustand(hinweis: "Verbinde einen Dienst über das Plus oben.")
                } else {
                    // A filter that no longer matches must always offer the way back, also when its chips are folded.
                    FilterLeerzustand(inbox: model.inbox)
                }
                Spacer()
            } else {
                ScrollView {
                    // The marker sits outside the lazy stack: scrolled far down it must keep reporting, or scrolling
                    // back up would never unfold the rows.
                    VStack(spacing: 0) {
                    LeistenSonde(raum: "leerliste")
                    LazyVStack(spacing: 2) {
                        // The cockpit sits above everything: a channel, not a chat, never sorted away. It
                        // appears only once the service is coupled; until then nothing hints at it.
                        if model.cockpit.isConfigured {
                            CockpitLeiste(model: model.cockpit,
                                          selected: model.showingCockpit ? model.cockpitConversation : nil) { id in
                                model.selectedIMChatID = nil
                                model.inbox.selectRoom(id: nil)
                                model.showingAssistant = false
                                model.cockpitConversation = id
                                model.showingCockpit = true
                            }
                        }
                        // Fixed order: stories, the assistant, then "Neu", then the normal list.
                        if !statusRooms.isEmpty {
                            SectionLabel("Status", zusatz: model.inbox.statusUnseenTotal > 0 ? "\(model.inbox.statusUnseenTotal) neu" : nil)
                            ForEach(statusRooms) { room in
                                Button { model.selectedIMChatID = nil; model.inbox.selectRoom(id: room.id) } label: {
                                    GewaehlteZeile(raum: room.id) { StatusRow(room: room, isSelected: $0) }
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("room.\(room.name)")
                                .contextMenu { RoomMenu(room: room) }
                            }
                            Rectangle().fill(Theme.line).frame(height: 1)
                                .padding(.horizontal, 8).padding(.vertical, 6)
                        }
                        // Unread chats next, so they can be worked off; the rest follows under its own heading.
                        if !neuEntries.isEmpty {
                            NeuKopf(anzahl: neuEntries.count, eingeklappt: inbox.preferences.unreadSectionCollapsed) {
                                inbox.preferences.unreadSectionCollapsed.toggle()
                            }
                            if !inbox.preferences.unreadSectionCollapsed {
                                ForEach(neuEntries) { entry in
                                    entryRow(entry, inNew: true)
                                }
                            }
                            Rectangle().fill(Theme.line).frame(height: 1)
                                .padding(.horizontal, 8).padding(.vertical, 6)
                        }
                        // The rest of the list under its own heading, clearly apart from "Neu".
                        if !neuEntries.isEmpty { SectionLabel(restTitel) }
                        // Chats first so switching conversations is always one click away, then message hits.
                        ForEach(activeEntries) { entry in
                            entryRow(entry)
                        }
                        if !importedEntries.isEmpty {
                            SectionLabel("Verlauf")
                            ForEach(importedEntries) { entry in
                                entryRow(entry)
                            }
                        }
                        if !hits.isEmpty {
                            SectionLabel("Nachrichten · \(hits.count)")
                            ForEach(showAllHits ? hits : Array(hits.prefix(6))) { hit in
                                Button {
                                    model.selectedIMChatID = nil
                                    model.inbox.selectRoom(id: hit.roomID)
                                    inbox.search = ""
                                    NotificationCenter.default.post(name: .composerFokus, object: nil)
                                } label: {
                                    SearchHitRow(hit: hit, roomName: model.inbox.roomName(for: hit.roomID), query: inbox.search)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("hit.\(hit.id)")
                            }
                            if hits.count > 6 {
                                Button(showAllHits ? "Weniger anzeigen" : "Alle \(hits.count) Treffer anzeigen") { showAllHits.toggle() }
                                    .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.cyan)
                                    .padding(.vertical, 6).frame(maxWidth: .infinity)
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
                    }
                }
                .leistenLage("leerliste", einklappen, abseits: $abseitsVomAnfang)
                .glitchScrollwaechter()
                // A branch that replaces the list (error, service without login, no rows) leaves no scroll to report:
                // show the rows again instead of leaving them folded with no way back.
                .onDisappear {
                    einklappen.aufklappen()
                    abseitsVomAnfang = false
                }
            }
        }
        .background(alignment: .topTrailing) { GlitchKantenKacheln(seite: .liste) }
        .background(Theme.bgSurface)
        .labelNeuDialog(model.inbox.preferences)
        // Another filter, service or search starts a new list: the rows belong on screen again.
        .onChange(of: model.inbox.listContext) { _, _ in
            einklappen.aufklappen()
            abseitsVomAnfang = false
        }
        // An empty result has no scroll left to report: its filter row must never stay folded with no way back.
        .onChange(of: model.inbox.visibleRooms.isEmpty) { _, leer in
            if leer { einklappen.aufklappen() }
        }
        .task {
            // The inbox shows Apple Messages rows too, so it loads them itself instead of
            // depending on the separate "Nachrichten" screen having been opened first.
            await model.nativeMessages.loadChats()
        }
        .task(id: model.inbox.search) {
            // Debounce: `.task(id:)` cancels this task on the next keystroke, so the server search
            // only runs for the term that stops changing instead of once per character.
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            await model.inbox.searchMessages()
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: InboxEntry, inNew: Bool = false) -> some View {
        switch entry {
        case .matrix(let room):
            Button {
                searchFocused = false
                model.selectedIMChatID = nil
                model.inbox.imOnly = false
                model.inbox.selectRoom(id: room.id)
                // The room may already be open: then nothing else moves the focus out of the search field.
                NotificationCenter.default.post(name: .composerFokus, object: nil)
            } label: {
                TippendeChatRow(room: room)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("room.\(room.name)")
            .contextMenu { RoomMenu(room: room, inNew: inNew) }
        case .imessage(let chat):
            Button {
                searchFocused = false
                model.inbox.selectRoom(id: nil)
                model.selectedIMChatID = chat.id
                model.nativeMessages.selected = chat.id
            } label: {
                GewaehlteZeile(chat: chat.id) { IMChatRow(chat: chat, isSelected: $0) }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("imchat.\(chat.id)")
        }
    }
}

/// Empty state of a service tile without a login: the tile filters, this offers the connection.
private struct DienstVerbindenHinweis: View {
    @Environment(AppModel.self) private var model
    let network: Network

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(network.displayName) ist noch nicht verbunden.")
                .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            Button("Dienst verbinden") { model.showingConnectService = true }
                .buttonStyle(ChipStyle(isOn: true))
                .accessibilityIdentifier("inbox.connectService")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }
}

/// Heading of the "Neu" section: count, chevron and a tap target for folding it away. The memory is the device
/// preference, so the section keeps its state across launches on both platforms.
private struct NeuKopf: View {
    let anzahl: Int
    let eingeklappt: Bool
    let umschalten: () -> Void

    var body: some View {
        Button(action: umschalten) {
            HStack(spacing: 6) {
                Image(systemName: eingeklappt ? "chevron.right" : "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                Text("NEU").font(.system(size: 11, weight: .semibold)).tracking(0.6)
                Text("\(anzahl)")
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 5).frame(minHeight: 16)
                    .background(GlitchForm(stufe: 2, ruhig: RuhigeDarstellung.shared.istAktiv).fill(Theme.magenta))
                Spacer(minLength: 4)
            }
            .foregroundStyle(Theme.cyan)
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(eingeklappt ? "Neu einblenden" : "Neu einklappen")
        .accessibilityLabel("Neu, \(anzahl) Chats")
        .accessibilityValue(eingeklappt ? "eingeklappt" : "ausgeklappt")
        .accessibilityHint("Blendet den Abschnitt ein oder aus")
        .accessibilityIdentifier("inbox.neuKopf")
    }
}

private struct SectionLabel: View {
    let text: String
    var zusatz: String?
    init(_ text: String, zusatz: String? = nil) { self.text = text; self.zusatz = zusatz }
    var body: some View {
        HStack(spacing: 5) {
            Text(text.uppercased()).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            if let zusatz {
                Text(zusatz).font(.system(size: 10, weight: .heavy, design: .monospaced)).foregroundStyle(Theme.cyan)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
    }
}

private struct SearchHitRow: View {
    let hit: SearchHit
    let roomName: String
    var query: String = ""
    @State private var hovered = false
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(roomName).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Spacer()
                Text(hit.timestamp.inboxLabel).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
            Text(highlighted).font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary).lineLimit(2)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(hovered ? Theme.hover : .clear))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

private extension SearchHitRow {
    /// Marks the search term in the snippet.
    var highlighted: AttributedString {
        var text = AttributedString(hit.body)
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty, let range = text.range(of: q, options: .caseInsensitive) {
            text[range].foregroundColor = Theme.textPrimary
            text[range].backgroundColor = Theme.cyan.opacity(0.22)
        }
        return text
    }
}
