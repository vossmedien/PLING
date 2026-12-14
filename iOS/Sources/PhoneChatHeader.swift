import MNCore
import MNMatrix
import SwiftUI

/// Isolates the chat's navigation title and toolbar from the timeline so `inbox.rooms` updates only re-evaluate the
/// header chrome and never touch the message list or composer.
struct PhoneChatHeaderModifier: ViewModifier {
    @Environment(InboxModel.self) private var inbox
    let roomID: String
    @Binding var appHinweis: String?
    let onSummarize: () -> Void
    let onSearch: () -> Void
    let onGallery: () -> Void
    let onProfile: () -> Void

    func body(content: Content) -> some View {
        let titel = inbox.roomName(for: roomID)
        let raum = inbox.rooms.first(where: { $0.id == roomID })
        content
            .navigationTitle(titel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    if let raum, OriginalAppMenu.sichtbar(room: raum) {
                        // The title is the chat menu: a third toolbar item would be pushed into a floating overflow
                        // button below the bar on iOS 27 (seen in the lab, docs/APP-WECHSEL.md).
                        Menu {
                            OriginalAppEintraege(room: raum, hinweis: $appHinweis)
                        } label: {
                            HStack(spacing: 4) {
                                GlitchTitel(titel)
                                    .font(.system(size: 17, weight: .bold, design: .monospaced)).lineLimit(1)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 10, weight: .bold))
                            }
                        }
                        .accessibilityLabel("Chat-Menü: \(titel)")
                        .accessibilityHint("Original-App und Anruf")
                        .accessibilityIdentifier("chat.originalapp.menue")
                    } else {
                        GlitchTitel(titel)
                            .font(.system(size: 17, weight: .bold, design: .monospaced)).lineLimit(1)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onSummarize) { Image(systemName: "list.bullet.rectangle") }
                        .accessibilityLabel("Überblick")
                        .accessibilityIdentifier("chat.summarize")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onSearch) { Image(systemName: "magnifyingglass") }
                        .accessibilityIdentifier("chat.search")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onGallery) { Image(systemName: "photo.on.rectangle") }
                        .accessibilityIdentifier("chat.gallery")
                }
                if let raum {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            ChatAktionMenu(inbox: inbox, room: raum)
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("Chat-Aktionen")
                        .accessibilityIdentifier("chat.aktionen")
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onProfile) {
                        PhoneRoomAvatar(roomID: roomID, name: titel, size: 28)
                    }
                    .accessibilityIdentifier("chat.profile")
                    .phoneZurueckZaehler(roomID: roomID)  // other unread chats beside the back arrow (#32)
                }
            }
    }
}

/// Isolated in-chat search bar so typing a search query does not re-evaluate the timeline behind it.
struct PhoneChatSearchBar: View {
    let conversation: ConversationModel
    @Binding var query: String
    @Binding var showSearch: Bool
    @Binding var scrollTarget: String?
    @FocusState private var chatSucheFokus: Bool

    var body: some View {
        let hits = conversation.searchLoaded(query)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(Theme.textSecondary)
                TextField("In diesem Chat suchen", text: $query)
                    .textFieldStyle(.plain).font(.subheadline)
                    .focused($chatSucheFokus)
                    .glitchEingabefeld(fokus: chatSucheFokus, text: query)
                    .accessibilityIdentifier("chat.search.field")
                Button { showSearch = false; query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            if query.count >= 2 {
                if hits.isEmpty {
                    Text("Keine Treffer im geladenen Verlauf").font(.caption).foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.bottom, 6)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(hits) { hit in
                                Button {
                                    scrollTarget = hit.id
                                    showSearch = false
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(hit.senderName).font(.caption.bold()).foregroundStyle(Theme.cyan)
                                        Text(hit.body).font(.caption).lineLimit(2).foregroundStyle(Theme.textPrimary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12).padding(.vertical, 5)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 180)
                }
            }
        }
        .background(Theme.bgSurface)
    }
}
